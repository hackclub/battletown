import { Controller } from "@hotwired/stimulus"

// The live total for the choices on an item or an order (colour, size). The page is already correct without this: it is server-rendered, the
// server checks every pick again and refuses a price that moved (`expected_coins`). This only adds the numbers up as the person picks, so
// they see the price before they press the button.
//
// It reads integers from `data-delta` (on each radio, or each <option> of a dropdown) and `data-min-delta` (on each group) and writes
// numbers and plain words with `textContent`. It never reads a label and never builds markup, so a choice's name can't do anything here.
//
// Values:  base      the price before any pick is added (the item's price, or the order's, plus what it keeps in groups no longer offered)
//          current   what an order holds now (0 on the item page: then the whole total has to be paid, not just the difference)
//          balance   the coins the person can use
//          label     the button's words before the amount ("Place order for"); empty leaves the button text alone
//          varies    some choice adds coins: until every group has a pick the price reads "from X coins"
// Targets: choice (radios / dropdowns), group, total (the live status line), price, from, after, difference, short, expectedCoins,
//          confirm and confirmAmount (the staff "charge the extra" tick), submit.
export default class extends Controller {
  static values = { base: Number, current: Number, balance: Number, label: String, varies: Boolean }
  static targets = ["choice", "group", "total", "price", "from", "after", "difference", "short", "expectedCoins", "confirm", "confirmAmount", "submit"]

  connect() {
    // The browser may bring back picks it remembers (back button, reload): the numbers follow what is checked, not what the server drew.
    this.update()
  }

  update() {
    const total = this.baseValue + this.chosenDeltas()
    const difference = total - this.currentValue
    // A new order pays the whole total; a change pays only the extra.
    const needed = this.currentValue > 0 ? difference : total
    const missing = Math.max(needed - this.balanceValue, 0)

    if (this.hasTotalTarget) this.totalTarget.textContent = `Total ${this.coins(total)}`
    if (this.hasPriceTarget) this.priceTarget.textContent = this.coins(this.floor(total))
    if (this.hasFromTarget) this.fromTarget.hidden = !this.from()
    if (this.hasAfterTarget) this.afterTarget.textContent = missing > 0 ? `Short by ${this.coins(missing)}` : this.coins(this.balanceValue - needed)
    if (this.hasDifferenceTarget) this.differenceTarget.textContent = this.differenceText(difference)
    if (this.hasExpectedCoinsTarget) this.expectedCoinsTarget.value = String(total)
    if (this.hasConfirmTarget) this.confirmTarget.hidden = difference <= 0
    if (this.hasConfirmAmountTarget) this.confirmAmountTarget.textContent = this.coins(Math.max(difference, 0))
    if (this.hasShortTarget) this.shortTarget.textContent = missing > 0 ? `You don't have enough coins for this. You need ${this.coins(missing)} more.` : ""
    this.submitTargets.forEach((button) => this.updateButton(button, total, missing))
  }

  // A button that can't succeed is marked aria-disabled, not disabled: it stays reachable by keyboard and says why. Only a button that places
  // the order is held back by being short of coins.
  guard(event) {
    const sender = event.submitter
    if (sender && !this.submitTargets.includes(sender)) return
    if (this.short) event.preventDefault()
  }

  // Enter on a radio would submit the form through its submit button: pressing Enter to confirm a pick must not place the order. Arrow keys
  // and Space still pick.
  holdEnter(event) {
    if (event.key === "Enter" && event.target.type === "radio") event.preventDefault()
  }

  get short() {
    return this.hasSubmitTarget && this.submitTarget.getAttribute("aria-disabled") === "true"
  }

  updateButton(button, total, missing) {
    if (this.labelValue) button.textContent = `${this.labelValue} ${this.coins(total)}`
    if (missing > 0) {
      button.setAttribute("aria-disabled", "true")
      this.describe(button, true)
    } else {
      button.removeAttribute("aria-disabled")
      this.describe(button, false)
    }
  }

  // Adds or takes away the shortage line in the button's description without touching the other ids the page keeps there.
  describe(button, on) {
    if (!this.hasShortTarget || !this.shortTarget.id) return
    const ids = (button.getAttribute("aria-describedby") || "").split(/\s+/).filter((id) => id && id !== this.shortTarget.id)
    if (on) ids.push(this.shortTarget.id)
    if (ids.length) button.setAttribute("aria-describedby", ids.join(" "))
    else button.removeAttribute("aria-describedby")
  }

  // The deltas of what is picked: a checked radio, or the chosen entry of a dropdown. "No choice" is 0. Anything that is not a number counts 0.
  chosenDeltas() {
    return this.choiceTargets.reduce((sum, input) => sum + this.number(this.pickedDelta(input)), 0)
  }

  pickedDelta(input) {
    if (input.tagName === "SELECT") return input.selectedOptions[0]?.dataset.delta
    return input.checked ? input.dataset.delta : 0
  }

  // Is there a group with no pick yet (nothing but "No choice" or "Choose" selected)?
  unchosenGroups() {
    return this.groupTargets.filter((group) => !this.pickIn(group))
  }

  pickIn(group) {
    return [...group.querySelectorAll("input[type=radio], select")].some((input) => {
      if (input.tagName === "SELECT") return input.value !== ""
      return input.checked && input.value !== ""
    })
  }

  from() {
    return this.variesValue && this.unchosenGroups().length > 0
  }

  // The price on show: the total, or while some group is still open the lowest it can be (a required group counts at its cheapest choice).
  floor(total) {
    if (!this.from()) return total
    return total + this.unchosenGroups().reduce((sum, group) => sum + this.number(group.dataset.minDelta), 0)
  }

  differenceText(difference) {
    if (difference > 0) return `${this.coins(difference)} more`
    if (difference < 0) return `${this.coins(-difference)} back`
    return "No change"
  }

  number(value) {
    const n = Number(value)
    return Number.isFinite(n) ? n : 0
  }

  coins(amount) {
    return `${amount.toLocaleString("en-US")} ${amount === 1 ? "coin" : "coins"}`
  }
}
