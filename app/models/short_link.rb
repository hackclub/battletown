# A short link staff manage at /admin/short_links: GET /<slug> redirects (302) to `destination_path` with the utm_* tags added.
# The landing page then records the visit exactly as it does for a hand-written UTM address (Analytics::RequestInfo), so there is
# no second attribution path. The utm values here are also accepted by that reader (see `known_values`), so a value staff type
# here is stored as typed instead of "other".
#
# Never an open redirect: the destination is a path on this site (starts with one "/", no scheme, host, backslash or "//").
# `clicks_count` counts people's visits (bots, prefetches and Do Not Track are left out, like the visit itself).
class ShortLink < ApplicationRecord
  SLUG_FORMAT = /\A[a-z0-9][a-z0-9-]{0,31}\z/
  UTM_FORMAT = /\A[a-z0-9_-]+\z/
  PATH_FORMAT = %r{\A/[A-Za-z0-9\-._~/]*\z}
  UTM_FIELDS = %i[utm_source utm_medium utm_campaign utm_content utm_term].freeze
  # Names that must never become a short link even though no route owns them today (static files, framework paths).
  EXTRA_RESERVED = %w[assets rails cable robots favicon sitemap apple-touch-icon manifest service-worker packs system public feedback].freeze # feedback: the feedback page /feedback (and the old Slack survey link page /feedback/<token>, gone but still opened from old messages)

  before_validation :normalize

  validates :slug, format: { with: SLUG_FORMAT, message: "can only use lowercase letters, numbers and dashes (up to 32)" },
                   uniqueness: { message: "is already used by another link" }
  validate :slug_not_reserved
  validates :utm_source, :utm_medium, presence: true, length: { maximum: 32 }
  validates :utm_campaign, presence: true, length: { maximum: 40 }
  validates :utm_content, :utm_term, length: { maximum: 60 }
  validates(*UTM_FIELDS, format: { with: UTM_FORMAT, message: "can only use lowercase letters, numbers, dashes and underscores" }, allow_nil: true)
  validates :destination_path, format: { with: PATH_FORMAT, message: "must be a page on this site, like / or /shop" }, length: { maximum: 120 }
  validate :destination_is_one_path
  validates :active, inclusion: { in: [ true, false ] }

  scope :newest_first, -> { order(created_at: :desc, id: :desc) }

  # The first path segment of every route, plus the extras: what /<slug> must never shadow.
  def self.reserved_slugs
    segments = Rails.application.routes.routes.filter_map do |route|
      first = route.path.spec.to_s.delete_prefix("/").split(%r{[/(.]}, 2).first
      first if first.present? && first.match?(/\A[a-z0-9_-]+\z/i)
    end
    (segments + EXTRA_RESERVED + Referral.all.map(&:slug)).map(&:downcase).uniq
  end

  # The values of one utm column across all links (inactive ones too, so old visits keep their label).
  def self.known_values(column)
    return [] unless UTM_FIELDS.include?(column.to_sym)

    distinct.pluck(column).compact
  rescue ActiveRecord::StatementInvalid, ActiveRecord::NoDatabaseError
    []
  end

  def self.active_scope = where(active: true)

  # An active link for a slug, else nil.
  def self.active_for(slug) = active_scope.find_by(slug: slug.to_s)

  # The address to send people to: the destination with the utm_* tags in the query string.
  def redirect_path
    query = UTM_FIELDS.filter_map { |field| "#{field}=#{CGI.escape(self[field])}" if self[field].present? }.join("&")
    "#{destination_path}?#{query}"
  end

  def public_path = "/#{slug}"

  def record_click! = self.class.update_counters(id, clicks_count: 1)

  private

  def normalize
    self.slug = slug.to_s.strip.downcase.delete_prefix("/")
    UTM_FIELDS.each { |field| self[field] = self[field].to_s.strip.downcase.presence }
    self.destination_path = destination_path.to_s.strip.presence || "/"
  end

  def slug_not_reserved
    errors.add(:slug, "is a page on the site already, so it can't be a short link") if slug.present? && self.class.reserved_slugs.include?(slug)
  end

  # The format allows "//" (which a browser reads as another site), so refuse it here.
  def destination_is_one_path
    errors.add(:destination_path, "must be a page on this site, like / or /shop") if destination_path.to_s.start_with?("//")
  end
end
