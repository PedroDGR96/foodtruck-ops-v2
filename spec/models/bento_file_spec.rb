require "rails_helper"

RSpec.describe BentoFile, type: :model do
  include ActiveJob::TestHelper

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

  describe ".by_term" do
    before do
      Tenancy.with_business(business) do
        create(:bento_file, business: business, name: "relatorio-faturamento.txt", note: "balanço do mês")
        create(:bento_file, business: business, name: "agenda.txt", note: "compromissos da semana")
      end
      other = create(:business)
      Tenancy.with_business(other) do
        create(:bento_file, business: other, name: "segredo-faturamento.txt", note: "outra casa")
      end
    end

    it "matches the term across name and note, case-insensitively" do
      names = Tenancy.with_business(business) { described_class.by_term("Faturamento").pluck(:name) }

      expect(names).to eq([ "relatorio-faturamento.txt" ])
    end

    it "matches on the note when the name differs" do
      names = Tenancy.with_business(business) { described_class.by_term("semana").pluck(:name) }

      expect(names).to eq([ "agenda.txt" ])
    end

    it "returns none for a blank term (caller falls back to listing)" do
      expect(Tenancy.with_business(business) { described_class.by_term("   ").to_a }).to be_empty
      expect(Tenancy.with_business(business) { described_class.by_term(nil).to_a }).to be_empty
    end

    it "returns none when nothing matches" do
      expect(Tenancy.with_business(business) { described_class.by_term("inexistente").to_a }).to be_empty
    end

    it "never leaks another business's files" do
      names = Tenancy.with_business(business) { described_class.by_term("faturamento").pluck(:name) }

      expect(names).to eq([ "relatorio-faturamento.txt" ])
    end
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

  def uploaded_file(content = "CONTEUDO", filename: "c.txt", type: "text/plain")
    tempfile = Tempfile.new("upload")
    tempfile.write(content)
    tempfile.rewind
    uploaded = ActionDispatch::Http::UploadedFile.new(tempfile: tempfile, filename: filename, type: type)
    [ uploaded, tempfile ]
  end

  it "rejects names longer than the limit" do
    Tenancy.with_business(business) do
      file = build(:bento_file, business: business, name: "x" * (BentoFile::NAME_LIMIT + 1))
      expect(file.valid?).to be(false)
      expect(file.errors[:name]).not_to be_empty
    end
  end

  it "rejects notes longer than the limit" do
    Tenancy.with_business(business) do
      file = build(:bento_file, business: business, note: "x" * (BentoFile::NOTE_LIMIT + 1))
      expect(file.valid?).to be(false)
      expect(file.errors[:note]).not_to be_empty
    end
  end

  it "rejects files over the byte limit" do
    Tenancy.with_business(business) do
      file = build(:bento_file, business: business, byte_size: BentoFile::LIMIT_BYTES + 1)
      expect(file.valid?).to be(false)
      expect(file.errors[:byte_size]).not_to be_empty
    end
  end

  it "rejects a missing or disallowed content type" do
    Tenancy.with_business(business) do
      [ nil, "", "application/x-msdownload" ].each do |content_type|
        file = build(:bento_file, business: business, content_type: content_type)
        expect(file.valid?).to be(false)
        expect(file.errors[:content_type]).not_to be_empty
      end
    end
  end

  it "accepts images, text subtrees with parameters, and common document types" do
    image = nil
    Tenancy.with_business(business) do
      image = build(:bento_file, business: business, content_type: "image/png")
      expect(image).to be_valid
      expect(build(:bento_file, business: business, content_type: "text/calendar; charset=utf-8")).to be_valid
      expect(build(:bento_file, business: business, content_type: "application/pdf")).to be_valid
      expect(build(:bento_file, business: business, content_type: "application/json")).to be_valid
    end

    expect(image.image?).to be(true)
  end

  it "creates + attaches transactionally, falling back to the filename" do
    uploaded, tempfile = uploaded_file("RELATORIO", filename: "auto.txt")

    file = Tenancy.with_business(business) do
      BentoFile.create_with_upload!(business: business, name: "", uploaded: uploaded)
    end

    expect(file.name).to eq("auto.txt")
    expect(file.byte_size).to eq(9)
    expect(file.content_type).to eq("text/plain")
    expect(file.blob.attached?).to be(true)
    expect(file.persisted?).to be(true)
  ensure
    tempfile&.close!
  end

  it "does not touch Active Storage when upload validation fails" do
    uploaded, tempfile = uploaded_file("RELATORIO", filename: "auto.txt")
    allow(ActiveStorage::Blob).to receive(:build_after_unfurling)
    blobs_before = ActiveStorage::Blob.count

    expect do
      Tenancy.with_business(business) do
        BentoFile.create_with_upload!(
          business: business,
          name: "x" * (BentoFile::NAME_LIMIT + 1),
          uploaded: uploaded
        )
      end
    end.to raise_error(ActiveRecord::RecordInvalid)

    expect(ActiveStorage::Blob).not_to have_received(:build_after_unfurling)
    expect(ActiveStorage::Blob.count).to eq(blobs_before)
  ensure
    tempfile&.close!
  end

  it "cleans bytes when service upload fails before the blob method returns" do
    uploaded, tempfile = uploaded_file("RELATORIO", filename: "auto.txt")
    keys = []
    allow(ActiveStorage::Blob).to receive(:build_after_unfurling).and_wrap_original do |original, **attributes|
      blob = original.call(**attributes)
      keys << blob.key
      blob
    end
    allow_any_instance_of(ActiveStorage::Blob).to receive(:upload_without_unfurling) do |blob, io|
      blob.service.upload(blob.key, io, checksum: blob.checksum)
      raise "upload failed"
    end
    blobs_before = ActiveStorage::Blob.count

    expect do
      Tenancy.with_business(business) do
        BentoFile.create_with_upload!(business: business, name: "n.txt", uploaded: uploaded)
      end
    end.to raise_error("upload failed")

    expect(keys).not_to be_empty
    expect(ActiveStorage::Blob.service.exist?(keys.first)).to be(false)
    expect(ActiveStorage::Blob.count).to eq(blobs_before)
  ensure
    tempfile&.close!
  end

  it "keeps a durable recovery row when service upload and all immediate cleanup paths fail" do
    uploaded, tempfile = uploaded_file("RELATORIO", filename: "auto.txt")
    keys = []
    allow(ActiveStorage::Blob).to receive(:build_after_unfurling).and_wrap_original do |original, **attributes|
      blob = original.call(**attributes)
      keys << blob.key
      blob
    end
    allow_any_instance_of(ActiveStorage::Blob).to receive(:upload_without_unfurling) do |blob, io|
      blob.service.upload(blob.key, io, checksum: blob.checksum)
      raise "upload failed"
    end
    allow(ActiveStorage::Blob.service).to receive(:delete).and_raise("service unavailable")
    allow(BentoBlobCleanupJob).to receive(:perform_later).and_raise("redis unavailable")
    allow(Rails.error).to receive(:report)

    expect do
      Tenancy.with_business(business) do
        BentoFile.create_with_upload!(business: business, name: "n.txt", uploaded: uploaded)
      end
    end.to raise_error("upload failed")

    record = ActiveStorage::Blob.find_by(key: keys.first)
    expect(record).to be_present
    expect(record.attachments).to be_empty
    expect(ActiveStorage::Blob.service.exist?(keys.first)).to be(true)

    allow(ActiveStorage::Blob.service).to receive(:delete).and_call_original
    BentoBlobCleanupJob.perform_now(keys.first)
    expect(ActiveStorage::Blob.where(key: keys.first)).not_to exist
  ensure
    allow(ActiveStorage::Blob.service).to receive(:delete).and_call_original if keys&.first
    BentoBlobCleanupJob.perform_now(keys.first) if keys&.first
    tempfile&.close!
  end

  it "keeps a recoverable global blob after the entire tenant transaction rolls back" do
    uploaded, tempfile = uploaded_file("RELATORIO", filename: "auto.txt")
    key = nil
    files_before = Tenancy.with_business(business) { BentoFile.count }

    expect do
      Tenancy.with_business(business) do
        file = BentoFile.create_with_upload!(business: business, name: "n.txt", uploaded: uploaded)
        key = file.blob.blob.key
        expect(ActiveStorage::Attachment.exists?(blob_id: file.blob.blob.id)).to be(true)
        raise "outer transaction failed"
      end
    end.to raise_error("outer transaction failed")

    record = ActiveStorage::Blob.find_by(key: key)
    expect(record).to be_present
    expect(record.attachments).to be_empty
    expect(ActiveStorage::Blob.service.exist?(key)).to be(true)
    expect(Tenancy.with_business(business) { BentoFile.count }).to eq(files_before)

    BentoBlobCleanupJob.perform_now(key)
    expect(ActiveStorage::Blob.where(key: key)).not_to exist
  ensure
    BentoBlobCleanupJob.perform_now(key) if key
    tempfile&.close!
  end

  it "rolls back the attachment and deletes bytes when attach fails after upload" do
    uploaded, tempfile = uploaded_file("RELATORIO", filename: "auto.txt")
    keys = []
    allow(ActiveStorage::Blob).to receive(:build_after_unfurling).and_wrap_original do |original, **attributes|
      blob = original.call(**attributes)
      keys << blob.key
      blob
    end
    allow_any_instance_of(ActiveStorage::Attached::One).to receive(:attach).and_raise("attach failed")
    blobs_before = ActiveStorage::Blob.count
    attachments_before = ActiveStorage::Attachment.count

    expect do
      Tenancy.with_business(business) do
        BentoFile.create_with_upload!(business: business, name: "n.txt", uploaded: uploaded)
      end
    end.to raise_error("attach failed")

    expect(ActiveStorage::Blob.service.exist?(keys.first)).to be(false)
    expect(ActiveStorage::Blob.count).to eq(blobs_before)
    expect(ActiveStorage::Attachment.count).to eq(attachments_before)
  ensure
    tempfile&.close!
  end

  it "keeps an unattached blob after attach cleanup and enqueue both fail inside a committed tenant transaction" do
    uploaded, tempfile = uploaded_file("RELATORIO", filename: "auto.txt")
    keys = []
    allow(ActiveStorage::Blob).to receive(:build_after_unfurling).and_wrap_original do |original, **attributes|
      blob = original.call(**attributes)
      keys << blob.key
      blob
    end
    allow_any_instance_of(ActiveStorage::Attached::One).to receive(:attach).and_raise("attach failed")
    allow(ActiveStorage::Blob.service).to receive(:delete).and_raise("service unavailable")
    allow(BentoBlobCleanupJob).to receive(:perform_later).and_raise("redis unavailable")

    Tenancy.with_business(business) do
      begin
        BentoFile.create_with_upload!(business: business, name: "n.txt", uploaded: uploaded)
      rescue RuntimeError
        nil
      end
    end

    record = ActiveStorage::Blob.find_by(key: keys.first)
    expect(record).to be_present
    expect(record.attachments).to be_empty

    allow(ActiveStorage::Blob.service).to receive(:delete).and_call_original
    BentoBlobCleanupJob.perform_now(keys.first)
    expect(ActiveStorage::Blob.where(key: keys.first)).not_to exist
  ensure
    allow(ActiveStorage::Blob.service).to receive(:delete).and_call_original if keys&.first
    BentoBlobCleanupJob.perform_now(keys.first) if keys&.first
    tempfile&.close!
  end

  it "rolls back and compensates the blob when the save fails" do
    uploaded, tempfile = uploaded_file("RELATORIO", filename: "auto.txt")
    allow_any_instance_of(BentoFile).to receive(:save!) { raise ActiveRecord::RecordNotSaved.new("boom") }
    purged_keys = []
    allow(ActiveStorage::Blob.service).to receive(:delete).and_wrap_original do |original, key|
      purged_keys << key
      original.call(key)
    end

    files_before = Tenancy.with_business(business) { BentoFile.count }
    attachments_before = ActiveStorage::Attachment.count
    blobs_before = ActiveStorage::Blob.count

    expect do
      Tenancy.with_business(business) do
        BentoFile.create_with_upload!(business: business, name: "n.txt", uploaded: uploaded)
      end
    end.to raise_error(ActiveRecord::RecordNotSaved)

    expect(purged_keys).not_to be_empty
    expect(ActiveStorage::Blob.service.exist?(purged_keys.first)).to be(false)
    expect(Tenancy.with_business(business) { BentoFile.count }).to eq(files_before)
    expect(ActiveStorage::Attachment.count).to eq(attachments_before)
    expect(ActiveStorage::Blob.count).to eq(blobs_before)
  ensure
    tempfile&.close!
  end

  it "keeps a durable cleanup record when service deletion and retry scheduling both fail" do
    uploaded, tempfile = uploaded_file("RELATORIO", filename: "auto.txt")
    keys = []
    allow(ActiveStorage::Blob).to receive(:build_after_unfurling).and_wrap_original do |original, **attributes|
      blob = original.call(**attributes)
      keys << blob.key
      blob
    end
    allow_any_instance_of(BentoFile).to receive(:save!).and_raise(ActiveRecord::RecordNotSaved)
    allow(ActiveStorage::Blob.service).to receive(:delete).and_raise("service unavailable")
    allow(BentoBlobCleanupJob).to receive(:perform_later).and_raise("redis unavailable")
    allow(Rails.error).to receive(:report)

    Tenancy.with_business(business) do
      expect do
        BentoFile.create_with_upload!(business: business, name: "n.txt", uploaded: uploaded)
      end.to raise_error(ActiveRecord::RecordNotSaved)
    end

    expect(ActiveStorage::Blob.where(key: keys.first)).to exist
    expect(Rails.error).to have_received(:report).twice

    allow(ActiveStorage::Blob.service).to receive(:delete).and_call_original
    BentoBlobCleanupJob.perform_now(keys.first)
    expect(ActiveStorage::Blob.service.exist?(keys.first)).to be(false)
    expect(ActiveStorage::Blob.where(key: keys.first)).not_to exist
  ensure
    allow(ActiveStorage::Blob.service).to receive(:delete).and_call_original if keys&.first
    BentoBlobCleanupJob.perform_now(keys.first) if keys&.first
    tempfile&.close!
  end

  it "durably schedules cleanup when immediate service deletion fails" do
    uploaded, tempfile = uploaded_file("RELATORIO", filename: "auto.txt")
    clear_enqueued_jobs
    keys = []
    allow(ActiveStorage::Blob).to receive(:build_after_unfurling).and_wrap_original do |original, **attributes|
      blob = original.call(**attributes)
      keys << blob.key
      blob
    end
    allow_any_instance_of(BentoFile).to receive(:save!).and_raise(ActiveRecord::RecordNotSaved)
    allow(ActiveStorage::Blob.service).to receive(:delete).and_raise("service unavailable")

    Tenancy.with_business(business) do
      expect do
        BentoFile.create_with_upload!(business: business, name: "n.txt", uploaded: uploaded)
      end.to raise_error(ActiveRecord::RecordNotSaved)
    end

    expect(ActiveStorage::Blob.where(key: keys.first)).to exist
    expect(BentoBlobCleanupJob).to have_been_enqueued.with(keys.first)

    allow(ActiveStorage::Blob.service).to receive(:delete).and_call_original
    BentoBlobCleanupJob.perform_now(keys.first)
  ensure
    allow(ActiveStorage::Blob.service).to receive(:delete).and_call_original if keys&.first
    BentoBlobCleanupJob.perform_now(keys.first) if keys&.first
    tempfile&.close!
  end
end
