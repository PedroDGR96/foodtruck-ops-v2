require "rails_helper"
require "tmpdir"

# The real test root holds thousands of leaked files and the shared test DB holds
# thousands of leaked rows, so every example here runs against its own temporary
# service root. That keeps the *byte* assertions hermetic against a known-small
# population.
#
# It does not -- and cannot -- make the row assertions absolute: the 1000+ real
# blob rows in the shared DB all look "dangling" from the point of view of an
# empty temp root, because this spec deliberately pairs a root with a database it
# does not belong to. That mismatch is itself worth pinning, so the row examples
# below assert on the bound and on behaviour, not on a global count.
RSpec.describe BentoStorageSweep do
  let(:sweep_root) { @sweep_root }

  before do
    @sweep_root = Dir.mktmpdir
    # Clone the configured service rather than constructing one: DiskService's
    # initializer swallows **options and never calls super, so a fresh
    # DiskService.new(root:, name:) comes back with a nil name and every blob
    # row then fails its service_name validation. dup carries the configured
    # name/public/instrumentation over, and root is a plain accessor.
    real = ActiveStorage::Blob.service
    allow(ActiveStorage::Blob).to receive(:service).
      and_return(real.dup.tap { |svc| svc.root = @sweep_root })
  end

  after do
    FileUtils.remove_entry(@sweep_root) if File.directory?(@sweep_root)
  end

  # Mirrors the ActiveStorage Disk layout: <key[0..1]>/<key[2..2]>/<key>
  def place(key, body = "x")
    path = File.join(sweep_root, key[0, 2], key[2, 2], key)
    FileUtils.mkdir_p(File.dirname(path))
    File.binwrite(path, body)
    path
  end

  def blob
    ActiveStorage::Blob.create_and_upload!(io: StringIO.new("b"), filename: "f.txt", content_type: "text/plain")
  end

  it "deletes files that no blob row references" do
    orphan = place("orphansweep0000000000000000000aa")

    result = described_class.call(dry_run: false)

    expect(File.exist?(orphan)).to be(false)
    expect(result.byte_orphans).to eq(1)
  end

  it "keeps a file whose blob row still exists" do
    kept = place(blob.key)

    described_class.call(dry_run: false)

    expect(File.exist?(kept)).to be(true)
  end

  it "reports counts without deleting anything on a dry run" do
    place("dryrunsweep000000000000000000dd")

    result = described_class.call(dry_run: true)

    expect(result.applied).to be(false)
    expect(result.byte_orphans).to eq(1)
    expect(disk_files.size).to eq(1)
  end

  it "never describes a dry run as having deleted anything" do
    # The summary is what someone reads to decide whether to type APPLY=1, so
    # "deleted" appearing in a dry-run report is worse than no report at all.
    place("wording0000000000000000000000dd")

    summary = described_class.call(dry_run: true).summary

    expect(summary).to start_with("dry run:")
    expect(summary).not_to include("deleted")
  end

  it "sums the bytes it would reclaim" do
    place("bytesweep000000000000000000ee", "a" * 512)

    expect(described_class.call.bytes_freed).to eq(512)
  end

  it "finds no byte orphans when every file is referenced" do
    place(blob.key)

    expect(described_class.call(dry_run: false).byte_orphans).to eq(0)
  end

  it "is idempotent -- a second pass finds nothing left to reclaim" do
    place("idempotentsweep00000000000000ff")

    first = described_class.call(dry_run: false)
    second = described_class.call(dry_run: false)

    expect(first.byte_orphans).to eq(1)
    expect(second.byte_orphans).to eq(0)
  end

  it "never deletes a dotfile such as .keep" do
    keep = File.join(sweep_root, ".keep")
    File.binwrite(keep, "")

    described_class.call(dry_run: false)

    expect(File.exist?(keep)).to be(true)
  end

  it "bounds row deletion and reports what it held back" do
    # The whole reason row deletion is bounded: pointed at a root that does not
    # match the database, every row looks dangling. Asserted literally so that
    # raising it to make a sweep "finish" is a visible, deliberate change.
    expect(described_class::MAX_ROW_PURGES).to eq(500)

    total = ActiveStorage::Blob.count
    stub_const("#{described_class}::MAX_ROW_PURGES", 2)

    result = described_class.call(dry_run: false)

    expect(result.row_orphans).to eq(2)
    expect(result.row_orphans_remaining).to eq(total - 2)
  end

  it "does not delete rows on a dry run" do
    before_rows = ActiveStorage::Blob.count

    described_class.call(dry_run: true)

    expect(ActiveStorage::Blob.count).to eq(before_rows)
  end

  it "refuses to run outside the test environment" do
    allow(Rails).to receive(:env).and_return(ActiveSupport::StringInquirer.new("production"))

    expect { described_class.call }.to raise_error(described_class::RefusedError, /test environment only/)
  end

  it "refuses when the storage service is not a Disk service" do
    # The guard asks one question -- does the service expose a root? -- so the
    # test supplies something that does not, rather than a real S3 client.
    allow(ActiveStorage::Blob).to receive(:service).and_return(Object.new)

    expect { described_class.call }.to raise_error(described_class::RefusedError, /not a Disk service/)
  end

  def disk_files
    Dir.glob(File.join(sweep_root, "**", "*")).select { |p| File.file?(p) }
  end
end
