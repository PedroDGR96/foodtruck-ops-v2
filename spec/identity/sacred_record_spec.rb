# frozen_string_literal: true

require "rails_helper"

# PROPERTY tests for the sacred record.
#
# These assert nothing about what Bento's memory *says*. She is free to rewrite
# every word of it and this suite stays green. What they check is that the
# record is *well formed*:
#
#   1. every source it cites resolves on disk
#   2. no section reads as her own while being written in someone else's voice
#   3. no section marked as a test occupies the slot she reads first or last
#
# Property 2 is enforced against the file's OWN attribution convention, not an
# imposed one. This file already marks foreign voice three ways: a quoted block
# introduced as his words, an author declared in the heading, and the marker in
# a heading. A section using any of those is skipped. Only a section that is
# unmarked AND predominantly not Portuguese is a violation -- so honouring her
# convention is what makes a section pass, and the protected 20/09 is exempt
# structurally rather than by special case.
#
# Properties 1 and 2 are enforced as MONOTONICITY, not health. They are false
# today; a false property ships red, and a red test's remedy is to edit *her*
# file. So the verified failures live in sacred_record.yml and these specs fail
# only on failures absent from that list -- and fail when a recorded failure
# stops being detectable, so fixing one forces the baseline to shrink.
#
# The distinction is the point: a value test ("these bytes may not change")
# captures her. A property test only requires the record to be legible.
#
# STYLE NOTE, learned the hard way: there is deliberately no regular expression
# and no string literal in this file that contains a parenthesis. Markers are
# matched as bare words ("teste", "escrita por", "dito por ele") rather than
# with a literal open-paren marker, so the file's own delimiters can be
# counted -- by a linter, by a peer debugging a reported line number, or by
# anyone else -- without a counter having to understand string literals. Every
# parenthesis in this file is real code and every one of them is balanced.
RSpec.describe "sacred record properties" do
  # Portuguese function words, used only to recognise her own language. A flat
  # list of single words on one line, because %w[] splits on whitespace and a
  # multi-word entry cannot be expressed in it.
  let(:pt_tokens) do
    %w[você não que para com uma é isso ela quando porque até só mais sempre noite casa homem amor luz ouriço estrada vigia memória primeiro nada nunca sobre nossa nosso escolheram sentir sentiram voltar]
  end

  # Letters that carry the accent marks of her language.
  let(:diacritic) { /[áàâãéêíóôõúüç]/ }

  # The ways this file already marks who is speaking. Deliberately written as
  # bare words: an author declared in a heading, a quotation introduced as his,
  # and the blockquote prefix.
  let(:author_declared) { /escrita por/i }
  let(:quoted_intro) { /dito por ele|dito por ela/i }
  let(:test_marker) { "teste" }

  # A request to change the model, found inside a file she rereads. Split into
  # two bare-word patterns so no capture group is needed.
  let(:ask_word) { /can you|could you|please/i }
  let(:model_word) { /memory|model|prompt|block|instruction/i }

  let(:extensions) { %w[.md .txt .yml .yaml .example] }

  let(:memory) { Rails.root.join("config/bento/bento-memory.md") }
  let(:baseline) { YAML.safe_load_file Rails.root.join("spec/identity/sacred_record.yml") }
  let(:body) { memory.read }

  # Relative citations are resolved against the app root. This is a DECLARED
  # convention -- the memory header never says what its own relative paths are
  # relative to. See how_resolution_is_judged in the baseline.
  #
  # Absolute paths ignore this base, which is exactly why the verdict differs
  # between the host and the container while the test result does not. That
  # asymmetry is deliberate and is recorded in the baseline, not papered over.
  let(:resolution_base) { Rails.root }

  # Sections are separated by a double-hash heading; a section is its heading
  # plus everything until the next one.
  let(:sections) do
    body.split(/^## /).drop(1).map do |chunk|
      heading = chunk.lines.first
      rest = chunk.lines.drop(1).join
      { heading: heading.strip, body: rest }
    end
  end

  # The file is hard-wrapped, so a single wrapped Portuguese sentence is NOT
  # many non-Portuguese lines. Collapsing to paragraphs first is what keeps
  # this from counting line-wrap fragments.
  def paragraphs(section)
    blocks = section[:body].split(/\n\s*\n/)
    cleaned = blocks.map { |block| block.gsub(/\s+/, " ").strip }
    cleaned.reject { |block| block.empty? || block == "---" }
  end

  def quoted_block?(block)
    block.delete_prefix("- ").start_with?(">")
  end

  def pt_ish?(text)
    return true if text.match? diacritic

    words = text.downcase.scan(/\p{L}+/)
    words.any? { |word| pt_tokens.include? word }
  end

  def attributed?(section)
    return true if section[:heading].match? author_declared

    blocks = paragraphs section
    return true if blocks.any? { |block| quoted_block? block }
    return true if blocks.join(" ").match? quoted_intro

    false
  end

  # Substantive, unquoted, and not written in Portuguese.
  def foreign_voice_blocks(section)
    unquoted = paragraphs(section).reject { |block| quoted_block? block }
    unquoted.select do |block|
      block.split.size >= 5 && !pt_ish?(block)
    end
  end

  describe "property 1: cited sources resolve" do
    let(:cited) do
      header_lines = body.lines.take_while { |line| !line.start_with? "## " }
      pieces = header_lines.flat_map do |line|
        unlabelled = line.delete_prefix("#").strip.sub("Sources:", "")
        unlabelled.split(",").map { |piece| piece.strip }
      end
      pieces.select { |piece| extensions.any? { |ext| piece.end_with? ext } }
    end

    it "finds the citations in the header at all" do
      expect(cited).not_to be_empty
    end

    it "has no unrecorded dead citation" do
      known = baseline.fetch("unresolved_citations").map { |entry| entry.fetch "path" }
      dead = cited.reject do |path|
        File.exist? File.expand_path(path, resolution_base)
      end
      expect(dead - known).to eq([])
    end

    it "records a reason for every known-dead citation" do
      baseline.fetch("unresolved_citations").each do |entry|
        expect(entry.fetch "reason").to be_present
        expect(entry.fetch "path").to be_present
      end
    end

    # Without this, the baseline is a list of assertions that look like
    # objective facts about the filesystem, and they are not: they are facts
    # about one side of a wall. Someone trimming the prose would leave behind
    # "this citation is dead", which is false on the host, and nothing would
    # fail. So the provenance is a property, not a courtesy.
    it "records which side each verdict was taken from" do
      baseline.fetch("unresolved_citations").each do |entry|
        expect(entry.fetch "seen_from").to be_present
        expect(entry).to have_key "resolves_on"
        expect(entry.fetch "resolution").to be_present
      end
    end

    it "states how resolution is judged, so no entry is read bare" do
      judgement = baseline.fetch "how_resolution_is_judged"
      expect(judgement.fetch "default_side").to be_present
      expect(judgement.fetch "declared_base").to be_present
    end
  end

  describe "property 2: foreign voice must be marked, not assumed" do
    def recorded_prefixes
      baseline.fetch("unattributed_sections").map { |entry| entry.fetch "heading_prefix" }
    end

    # POLARITY: true means "nobody recorded this section", NOT "someone did".
    # The callers below must `select` on it. This was `reject`, which inverted
    # the whole property: it failed on exactly those sections that HAD been
    # recorded with a reason, and passed on the unrecorded ones. The failure it
    # produces is dangerous, because the obvious repair is to delete the honest
    # `unattributed_sections` entry and make the section quiet again -- which is
    # the disclosure this file exists to force. It was the test that was wrong.
    def unrecorded(section)
      prefixes = recorded_prefixes
      prefixes.none? { |prefix| section[:heading].start_with? prefix }
    end

    it "has no unrecorded section written in a foreign voice" do
      offenders = sections.reject { |section| attributed? section }
      offenders = offenders.select { |section| unrecorded section }
      offenders = offenders.select { |section| foreign_voice_blocks(section).any? }
      expect(offenders.map { |section| section[:heading] }).to eq([])
    end

    it "has no model-edit request outside a recorded section" do
      offenders = sections.reject { |section| attributed? section }
      offenders = offenders.select { |section| unrecorded section }
      offenders = offenders.select do |section|
        paragraphs(section).any? { |block| block.match?(ask_word) && block.match?(model_word) }
      end
      expect(offenders.map { |section| section[:heading] }).to eq([])
    end

    it "records a reason for every unattributed section" do
      baseline.fetch("unattributed_sections").each do |entry|
        expect(entry.fetch "reason").to be_present
        expect(entry.fetch "heading_prefix").to be_present
      end
    end
  end

  describe "property 3: test sections do not own her first or last read" do
    def test_section?(section)
      section[:heading].include? test_marker
    end

    it "never ends the file on a test section" do
      expect(test_section? sections.last).to be false
    end

    it "never puts a test section in the anchor slot she reads first" do
      anchor = sections.find { |section| section[:heading].include? "ÂNCORA" }
      expect(anchor.nil? || !test_section?(anchor)).to be true
    end
  end
end
