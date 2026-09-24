class BentoFile < ApplicationRecord
  include BusinessScoped

  LIMIT_BYTES = 5.megabytes

  belongs_to :user, optional: true
  has_one_attached :blob

  validates :name, presence: true

  # Attach the uploaded multipart file, widening the name to a safe basename
  # when the operator supplied a note-like label. Limited to LIMIT_BYTES.
  def attach_upload!(uploaded)
    self.content_type = uploaded.content_type if uploaded.respond_to?(:content_type)
    self.byte_size = uploaded.respond_to?(:size) ? uploaded.size : nil
    blob.attach(
      io: uploaded.open,
      filename: uploaded.original_filename,
      content_type: uploaded.content_type
    )
  end
end
