# A ship someone made in another Hack Club YSWS (Crescent, later Terra), copied here when their email matched, so nothing that shows it
# (the picker, the project card's origin, staff) depends on Airtable. `ysws` is the program key (YswsImport::PROGRAMS), `record_id` the
# row's id in the Unified YSWS base (one row belongs to one account: the unique index, and why importing twice makes no second project).
# Each one is also a normal Project (`project`), inactive until picked. The screenshot is the re-encoded WebP bytes (Airtable's own links expire
# within hours); list queries use `listed`, which never loads them. See YswsImport.
class ImportedShip < ApplicationRecord
  CONTENT_TYPE = "image/webp".freeze

  belongs_to :user
  belongs_to :project, optional: true

  validates :ysws, inclusion: { in: YswsImport::PROGRAMS }
  validates :record_id, presence: true, uniqueness: { scope: :ysws }
  validates :title, presence: true, length: { maximum: 100 }

  scope :for_program, ->(key) { where(ysws: key.to_s) }
  scope :newest_first, -> { order(Arel.sql("approved_on DESC NULLS LAST"), id: :desc) }
  scope :picked, -> { where.not(picked_at: nil) }
  # Without the picture's bytes, but knowing whether there is one (screenshot?).
  scope :listed, -> { select(column_names - [ "screenshot" ]).select("(screenshot IS NOT NULL) AS has_screenshot") }

  def picked? = picked_at.present?

  def screenshot? = has_attribute?(:has_screenshot) ? self[:has_screenshot] : screenshot.present?

  def program = YswsImport::Program.lookup(ysws)

  # Makes this ship a Battletown project, named and described from the ship, never active (a new project is only active when it is the person's
  # first, so that is undone: picking decides which one is). A link that is not a repository link or not https is left blank for the person to fill in
  # later, as is anything else the normal validations refuse. Returns the project, or nil when none could be made (the person is at the project
  # limit). Once: a ship that has its project returns it.
  def ensure_project!
    return project if project
    return if user.projects.count >= Project::MAX_PER_USER

    made = build_project(urls: true)
    made = build_project(urls: false) unless made.save
    return unless made.persisted?

    made.update_columns(active: false) if made.active?
    update!(project: made)
    made
  end

  # Records the person's pick: the ship's project becomes their active one. Once: a second call changes nothing.
  def pick!
    user.with_lock do
      made = ensure_project! || project
      made&.make_active!
      update!(picked_at: Time.current) unless picked?
      made
    end
  end

  # The person chose to start something new: nothing is offered again; the ships stay as inactive projects, and no bonus is paid.
  def self.decline_all!(user, ysws)
    user.imported_ships.for_program(ysws).where(declined_at: nil).update_all(declined_at: Time.current, updated_at: Time.current)
  end

  private

  def build_project(urls:)
    user.projects.build(name: title, kind: "undecided", idea: description&.first(Project::IDEA_MAX),
                        repo_url: (usable_repo_url if urls), demo_url: (usable_demo_url if urls))
  end

  def usable_repo_url = (Projects::RepoUrl.normalize(code_url.to_s) if code_url.to_s.start_with?("https://"))

  def usable_demo_url = (playable_url if playable_url.to_s.start_with?("https://"))
end
