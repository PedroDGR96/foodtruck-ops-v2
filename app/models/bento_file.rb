require "pg"

class BentoFile < ApplicationRecord
  include BusinessScoped

  LIMIT_BYTES = 5.megabytes
  VISION_MAX_BYTES = 2.megabytes
  NAME_LIMIT = 255
  NOTE_LIMIT = 2_000

  # Content types the share tool accepts. Images serve the vision path; text and
  # the common document types keep manual `/share` working. Anything else is
  # rejected rather than silently stored.
  ALLOWED_CONTENT_TYPES = [
    "text/plain", "text/markdown", "text/csv", "text/html",
    "application/json", "application/pdf", "application/octet-stream"
  ].freeze

  belongs_to :user, optional: true
  has_one_attached :blob

  validates :name, presence: true, length: { maximum: NAME_LIMIT }
  validates :note, length: { maximum: NOTE_LIMIT }
  validates :byte_size, presence: true, numericality: { only_integer: true, less_than_or_equal_to: LIMIT_BYTES }
  validate :content_type_allowed

  def self.create_with_upload!(business:, uploaded:, name:, note: nil, user: nil)
    file = new(business: business, user: user,
               name: name.to_s.presence || uploaded.original_filename.to_s, note: note)
    file.content_type = uploaded.content_type if uploaded.respond_to?(:content_type)
    file.byte_size = uploaded.respond_to?(:size) ? uploaded.size : nil
    raise ActiveRecord::RecordInvalid, file unless file.valid?

    key = ActiveStorage::Blob.generate_unique_secure_token
    blob = create_durable_blob(uploaded, key)
    blob.upload_without_unfurling(uploaded.open)
    file.transaction(requires_new: true) do
      file.blob.attach(blob)
      file.save!
    end
    file
  rescue StandardError
    cleanup_failed_upload(key)
    raise
  end

  # Attach an already-created file row (kept for compatibility; the upload
  # controller uses create_with_upload!).
  def attach_upload!(uploaded)
    self.content_type = uploaded.content_type if uploaded.respond_to?(:content_type)
    self.byte_size = uploaded.respond_to?(:size) ? uploaded.size : nil
    blob.attach(
      io: uploaded.open,
      filename: uploaded.original_filename,
      content_type: uploaded.content_type
    )
  end

  def image?
    normalized_content_type.start_with?("image/")
  end

  def self.accepted_content_type?(value)
    content_type = value.to_s.split(";", 2).first&.strip&.downcase
    return false if content_type.blank?
    return true if content_type.start_with?("image/")

    content_type.start_with?("text/") || ALLOWED_CONTENT_TYPES.include?(content_type)
  end

  # Case-insensitive search over the shared name and the optional note, used by
  # the `/share *termo*` console command. Stays on the default BusinessScoped
  # scope, so callers still need the usual RLS/with_business discipline around
  # it; a blank term matches nothing so the caller can fall back to listing.
  def self.by_term(term)
    query = term.to_s.strip
    return none if query.blank?

    escaped = ActiveRecord::Base.sanitize_sql_like(query)
    where("name ILIKE :q OR note ILIKE :q", q: "%#{escaped}%")
  end

  private

  def self.create_durable_blob(uploaded, key)
    blob = ActiveStorage::Blob.build_after_unfurling(
      io: uploaded.open,
      filename: uploaded.original_filename,
      content_type: uploaded.content_type,
      key: key
    )
    now = Time.current
    connection = durable_blob_connection
    id = connection.transaction do
      sql = <<~SQL
        INSERT INTO active_storage_blobs
          (key, filename, content_type, metadata, service_name, byte_size, checksum, created_at)
        VALUES ($1, $2, $3, $4, $5, $6, $7, $8)
        RETURNING id
      SQL
      connection.exec_params(sql, [
        blob.key,
        blob.filename,
        blob.content_type,
        blob.metadata.to_json,
        blob.service_name,
        blob.byte_size,
        blob.checksum,
        now
      ]).first.fetch("id")
    end
    connection.close
    connection = nil
    ActiveStorage::Blob.find(id)
  ensure
    connection&.close
  end

  def self.durable_blob_connection
    config = ActiveRecord::Base.connection_pool.db_config.configuration_hash
    options = {
      host: config[:host],
      port: config[:port],
      dbname: config[:database],
      user: config[:username],
      password: config[:password],
      sslmode: config[:sslmode] || "prefer",
      connect_timeout: 5,
      application_name: "bento-blob-durability"
    }.compact
    PG.connect(**options)
  end

  def self.delete_durable_blob(key)
    connection = durable_blob_connection
    connection.exec_params("DELETE FROM active_storage_blobs WHERE key = $1", [ key ])
  ensure
    connection&.close
  end

  def self.cleanup_failed_upload(key)
    return if key.blank?

    ActiveStorage::Blob.service.delete(key)
    delete_durable_blob(key)
  rescue StandardError => cleanup_error
    Rails.error.report(
      cleanup_error,
      handled: true,
      severity: :error,
      context: { event: "bento_file_upload_cleanup_failed", blob_key: key }
    )
    begin
      BentoBlobCleanupJob.perform_later(key)
    rescue StandardError => enqueue_error
      Rails.error.report(
        enqueue_error,
        handled: true,
        severity: :error,
        context: { event: "bento_file_upload_cleanup_enqueue_failed", blob_key: key }
      )
    end
  end

  def content_type_allowed
    return if self.class.accepted_content_type?(content_type)

    errors.add(:content_type, "não aceito (#{content_type})")
  end

  def normalized_content_type
    content_type.to_s.split(";", 2).first&.strip&.downcase.to_s
  end
end
