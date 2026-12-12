import { Controller } from "@hotwired/stimulus"

// Keeps the Write page honest about where an entry is going, as "Post to"
// changes: the Post button names the journal or community, the "Community"
// field shows for "Another community", and "Show this entry to" names
// its levels the way a community means them ("private" there is every
// administrator, not just you).
//
// The page arrives already right for what's chosen, so nothing changes until
// someone changes it.
const OTHER_COMMUNITY = "+"

export default class extends Controller {
  static targets = [ "select", "other", "name", "security", "submit" ]
  static values = { journal: String }

  connect() {
    this.showNameField()
  }

  update() {
    this.showNameField()

    const chosen = this.selectTarget.value
    const other = chosen === OTHER_COMMUNITY
    const destination = other ? this.nameTarget.value.trim() || "another community" : chosen || this.journalValue
    this.submitTarget.value = `Post to: ${destination}`

    for (const option of this.securityTarget.options) {
      option.textContent = chosen ? option.dataset.communityLabel : option.dataset.journalLabel
    }
  }

  // Disabled while hidden, so a name typed and then decided against isn't
  // sent, and can't be a problem nobody can see.
  showNameField() {
    const other = this.selectTarget.value === OTHER_COMMUNITY
    this.otherTarget.hidden = !other
    this.nameTarget.disabled = !other
  }
}
