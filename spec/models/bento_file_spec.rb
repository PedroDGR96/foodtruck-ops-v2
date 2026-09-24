require "rails_helper"

RSpec.describe BentoFile, type: :model do
  let(:business) { create(:business) }

  it "requires a name" do
    file = nil
    valid = Tenancy.with_business(business) do
      file = build(:bento_file, business: business, name: nil)
      file.valid?
    end

    expect(valid).to be(false)
    expect(file.errors[:name]).not_to be_empty
  end

  it "attaches the uploaded multipart file and stamps content type and size" do
    tempfile = Tempfile.new("upload")
    tempfile.write("RELATORIO")
    tempfile.rewind
    uploaded = ActionDispatch::Http::UploadedFile.new(
      tempfile: tempfile,
      filename: "relatorio.txt",
      type: "text/plain"
    )

    file = Tenancy.with_business(business) do
      record = create(:bento_file, business: business, name: "relatorio.txt")
      record.attach_upload!(uploaded)
      record.save!
      record
    end

    expect(file.content_type).to eq("text/plain")
    expect(file.byte_size).to eq(9)
    expect(file.blob.attached?).to be(true)
  ensure
    tempfile&.close!
  end
end
