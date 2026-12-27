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
//          wasBase   during the sale: the old price before any pick's old surcharge (`data-was-delta`, else its `data-delta`) is added
//          art       "image" or "cutout": which of a choice's pictures (`data-image`, `data-cutout`) the art target shows
//          coinsPerHour  the rate the pop-up's hours left are worked out at (the same rounding as Prize.hours_for)
//          saved     the goal's picks as one string (ShopHelper#option_picks_signature): "Update goal" shows once what is checked differs
// Targets: choice (radios / dropdowns), group, total (the live status line), price, from, after, difference, short, expectedCoins,
//          confirm and confirmAmount (the staff "charge the extra" tick), submit; on an item also sale and was (the struck old total), art and
//          emoji (the picture), and in the Armoury pop-up meter, progress, coinsText and hours (the progress bar and its words), kept and update
//          (the goal's two buttons), redeem (shown only while the chosen total is within the balance) and goal (the goal button, primary while
//          Redeem is hidden).
export default class extends Controller {
  static values = { base: Number, current: Number, balance: Number, label: String, varies: Boolean, wasBase: Number, art: String,
                    coinsPerHour: Number, saved: String }
  static targets = ["choice", "group", "total", "price", "from", "after", "difference", "short", "expectedCoins", "confirm", "confirmAmount", "submit",
                    "sale", "was", "art", "emoji", "meter", "progress", "coinsText", "hours", "kept", "update", "redeem", "goal"]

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
    const shown = this.floor(total)
    this.showSale(shown)
    this.showMeter(shown)
    this.showRedeem(shown)
    this.showArt()
    this.showGoal()
  }

  // The struck old total during the sale: the old price plus each pick's old surcharge (and a required group nobody picked in at its cheapest),
  // shown only while it is above the price on show.
  showSale(shown) {
    if (!this.hasWasTarget) return
    const was = this.wasBaseValue + this.choiceTargets.reduce((sum, input) => sum + this.number(this.pickedWasDelta(input)), 0) +
      this.unchosenGroups().reduce((sum, group) => sum + this.number(group.dataset.minWasDelta ?? group.dataset.minDelta), 0)
    this.wasTarget.textContent = this.coins(was)
    if (this.hasSaleTarget) this.saleTarget.hidden = was <= shown
  }

  // The pop-up's progress bar and its words, for the price of what is chosen: "12 / 50" and the hours still to code, or "Enough".
  showMeter(price) {
    if (!this.hasProgressTarget) return
    const enough = this.balanceValue >= price
    this.progressTarget.setAttribute("max", String(price))
    this.progressTarget.setAttribute("value", String(Math.min(this.balanceValue, price)))
    this.progressTarget.textContent = `${this.coins(this.balanceValue)} of ${this.coins(price)}`
    if (this.hasCoinsTextTarget) {
      this.coinsTextTarget.textContent = enough ? "Enough" : `${this.balanceValue.toLocaleString("en-US")} / ${price.toLocaleString("en-US")}`
    }
    if (this.hasMeterTarget) this.meterTarget.classList.toggle("shop-sheet__price--done", enough)
    if (this.hasHoursTarget) {
      this.hoursTarget.textContent = enough ? "" : this.hoursLeftText(price - this.balanceValue)
      this.hoursTarget.hidden = enough
    }
  }

  // The pop-up's "Redeem" only while the chosen price is within the balance (the order page would only say "Short by"); while it is hidden the
  // goal button is the primary one, as the server draws it.
  showRedeem(price) {
    if (!this.hasRedeemTarget) return
    const enough = this.balanceValue >= price
    this.redeemTarget.hidden = !enough
    this.goalTargets.forEach((button) => button.dataset.variant = enough ? "cream" : "primary")
  }

  // The same words and rounding as the pop-up's server-drawn line: Prize.hours_for (tenths, half up), then whole hours.
  hoursLeftText(coins) {
    const hours = Math.round((coins * 10) / (this.coinsPerHourValue || 1)) / 10
    if (hours < 1) return "under an hour left"
    const whole = Math.round(hours)
    return `about ${whole} ${whole === 1 ? "hour" : "hours"} left`
  }

  // The picked choice's picture (the first group whose pick has one), else the item's own (`data-base` on the picture), else the emoji. Only
  // same-origin paths from the server are used, set as `src`; nothing else about the page changes.
  showArt() {
    if (!this.hasArtTarget || !this.artValue) return
    const picked = this.groupTargets.map((group) => this.pickedPicture(group)).find((path) => path)
    const src = [picked, this.artTarget.dataset.base].find((path) => this.samePath(path))
    if (src && this.artTarget.getAttribute("src") !== src) this.artTarget.setAttribute("src", src)
    this.artTarget.hidden = !src
    if (this.hasEmojiTarget) this.emojiTarget.hidden = Boolean(src)
  }

  pickedPicture(group) {
    const select = group.querySelector("select")
    const picked = select ? select.selectedOptions[0] : group.querySelector("input[type=radio]:checked")
    return picked?.dataset[this.artValue]
  }

  samePath(path) {
    return typeof path === "string" && path.startsWith("/") && !path.startsWith("//")
  }

  // On the player's goal: "Your goal" while the picks are the goal's, "Update goal" once they differ.
  showGoal() {
    if (!this.hasUpdateTarget) return
    const same = this.signature() === this.savedValue
    this.updateTarget.hidden = same
    if (this.hasKeptTarget) this.keptTarget.hidden = !same
  }

  // What is checked, as ShopHelper#option_picks_signature writes the goal's picks: "options[group]=option" pairs, sorted, joined by "&".
  signature() {
    return this.choiceTargets.filter((input) => input.tagName === "SELECT" ? input.value !== "" : input.checked && input.value !== "")
      .map((input) => `${input.name}=${input.value}`).sort().join("&")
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

  // A pick's surcharge before the sale: its old one when it has one, else its delta.
  pickedWasDelta(input) {
    const picked = input.tagName === "SELECT" ? input.selectedOptions[0] : (input.checked ? input : null)
    return picked ? (picked.dataset.wasDelta ?? picked.dataset.delta) : 0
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
