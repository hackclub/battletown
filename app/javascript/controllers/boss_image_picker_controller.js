import { Controller } from "@hotwired/stimulus"

// The "add pictures" form on /admin/bosses/images: shows what was chosen (a small thumbnail and the file name for each) before anything is
// uploaded, and says so when more files were chosen than one upload takes. Progressive enhancement: the form posts the same files without it.
// A chosen file is read in the browser as a data: URL, which the content security policy allows for images (a blob: URL it does not).
export default class extends Controller {
  static targets = ["input", "list", "summary"]
  static values = { max: Number }

  pick() {
    const files = Array.from(this.inputTarget.files)
    this.listTarget.replaceChildren()
    files.forEach((file) => this.listTarget.append(this.item(file)))
    this.listTarget.hidden = files.length === 0
    this.summaryTarget.textContent = this.summary(files.length)
  }

  item(file) {
    const row = document.createElement("li")
    const name = document.createElement("span")
    name.textContent = file.name
    if (file.type.startsWith("image/")) {
      const picture = document.createElement("img")
      picture.alt = ""
      picture.className = "admin-boss-pick__thumb"
      const reader = new FileReader()
      reader.onload = () => { picture.src = reader.result }
      reader.readAsDataURL(file)
      row.append(picture)
    }
    row.append(name)
    return row
  }

  summary(count) {
    if (count === 0) return ""
    if (this.maxValue > 0 && count > this.maxValue) return `${count} pictures chosen, but one upload takes up to ${this.maxValue}. Choose fewer and add the rest in another go.`
    return `${count} ${count === 1 ? "picture" : "pictures"} chosen.`
  }
}
