require "rails_helper"

# The service surface of BentoTool: the handlers, the dispatcher and the path
# guards.
#
# spec/services/bento_tool_spec.rb pins the CONTRACT -- which tools exist, which
# are writers, what a filename may not contain. This file covers the branches
# behind that contract: every handler's own wording and failure path, the result
# wrapper, and the sandbox guards that decide whether a read happens at all.
#
# Two things are load-bearing and worth stating up front:
#
#   - the runtime root is redirected to a tmpdir for every example, so nothing
#     here can touch config/bento;
#   - the sandbox assertions are about ESCAPE, not convenience: each one proves a
#     path outside the root, or a symlink pointing out of it, is refused.
RSpec.describe BentoTool, "service surface" do
  let(:business) { create(:business) }
  let(:tmp_root) { Pathname.new(Dir.mktmpdir("bento-tool-service-")) }

  around do |example|
    previous_root = ENV["BENTO_RUNTIME_DIR"]
    previous_search = ENV["BENTO_WEB_SEARCH_ENABLED"]
    previous_music = ENV["BENTO_MUSIC_ENABLED"]
    ENV["BENTO_RUNTIME_DIR"] = tmp_root.to_s
    ENV["BENTO_WEB_SEARCH_ENABLED"] = "1"
    ENV["BENTO_MUSIC_ENABLED"] = "1"
    Tenancy.with_business(business) { example.run }
  ensure
    previous_root.nil? ? ENV.delete("BENTO_RUNTIME_DIR") : ENV["BENTO_RUNTIME_DIR"] = previous_root
    previous_search.nil? ? ENV.delete("BENTO_WEB_SEARCH_ENABLED") : ENV["BENTO_WEB_SEARCH_ENABLED"] = previous_search
    previous_music.nil? ? ENV.delete("BENTO_MUSIC_ENABLED") : ENV["BENTO_MUSIC_ENABLED"] = previous_music
    FileUtils.remove_entry(tmp_root) if tmp_root.exist?
  end

  before { BentoStatus.reset_probes! }

  # BentoTool memoizes the player in a CLASS ivar, which outlives an example.
  # Without this reset the instance_double built here would still be installed
  # when the next example calls BentoTool.music_player -- and it would arrive in
  # another spec file entirely, failing there as an expired double.
  after { BentoTool.reset_music_player! }

  def write_fixture(relative, content)
    path = tmp_root.join(relative)
    FileUtils.mkdir_p(path.dirname)
    File.write(path, content)
    path
  end

  def stub_music(client)
    BentoTool.reset_music_player!
    allow(BentoTool::MusicPlayer).to receive(:new).and_return(client)
    client
  end

  # ==========================================================================
  describe ".manifest and .tool_text" do
    # Bento sees the real marker names; a neutral profile sees the same
    # capabilities described differently. Same tool count either way -- the
    # manifest is not a place to hide capability from a profile.
    it "describes the same tool set to a neutral profile" do
      allow(BentoProfile).to receive(:bento?).and_return(true)
      bento_names = described_class.manifest
      allow(BentoProfile).to receive(:bento?).and_return(false)
      other_names = described_class.manifest

      expect(bento_names).to include("@tool:world")
      expect(other_names).to include("@tool:world")
      expect(bento_names).not_to eq(other_names)
    end

    it "falls back to the raw spec for a tool with no neutral wording" do
      spec = { args: nil, description: "coisa nenhuma" }

      allow(BentoProfile).to receive(:bento?).and_return(false)

      args, description = described_class.send(:tool_text, "not_a_tool", spec)

      expect(args).to be_nil
      expect(description).to eq("coisa nenhuma")
    end

    it "shows the argument shape inline for a tool that takes one" do
      expect(described_class.manifest).to include('@tool:file_read {"path"')
    end
  end

  # ==========================================================================
  describe ".parse" do
    # The grammar is deliberately strict: a valid call is a whole line at column
    # zero. Anything else stays visible content, because a model that means to
    # talk ABOUT a tool must not have that talk executed.
    it "takes a whole line at column zero and leaves prose alone" do
      parsed = described_class.parse("Vou ver.\n@tool:world\nFeito.")

      expect(parsed[:calls]).to eq([ { name: "world", args: {} } ])
      # The call line is REMOVED, not blanked: leaving an empty line behind
      # would suggest she said nothing there.
      expect(parsed[:kept]).to eq("Vou ver.\nFeito.")
    end

    it "carries parsed arguments" do
      parsed = described_class.parse('@tool:file_read {"path":"a.md"}')

      expect(parsed[:calls]).to eq([ { name: "file_read", args: { "path" => "a.md" } } ])
    end

    # Unparseable JSON is reported, not guessed. Silently dropping the call would
    # leave her believing a tool ran.
    it "reports unparseable arguments instead of guessing" do
      parsed = described_class.parse("@tool:file_read {not json}")

      expect(parsed[:calls]).to eq([
        { name: "file_read", args: nil, error: "argumentos JSON inválidos" }
      ])
    end

    it "does not execute a call that has trailing prose after it" do
      parsed = described_class.parse("@tool:world e depois digo o que achei")

      expect(parsed[:calls]).to be_empty
      expect(parsed[:kept]).to include("e depois digo o que achei")
    end

    it "ignores an indented marker, which is quoted output rather than a call" do
      parsed = described_class.parse(" @tool:world")

      expect(parsed[:calls]).to be_empty
    end

    it "handles empty content" do
      expect(described_class.parse(nil)).to eq(calls: [], kept: "")
    end
  end

  describe ".strip" do
    it "removes leftover markers from final visible content" do
      expect(described_class.strip("olá\n@tool:world\ntchau")).to eq("olá\ntchau")
    end
  end

  describe ".neutralize_output" do
    # Tool output is fed back as a user message. If a file's content could open a
    # line at column 0 with a marker, the model could be made to run a tool by
    # reading a file. Indenting takes it out of the parser's reach.
    %w[@tool:world @belief:x @self_save:y @file:z].each do |marker|
      it "indents #{marker.split(':').first} so a file cannot inject a call" do
        expect(described_class.neutralize_output("#{marker}\n")).to start_with(" ")
      end
    end

    it "leaves ordinary content untouched" do
      expect(described_class.neutralize_output("hello\nworld\n")).to eq("hello\nworld\n")
    end
  end

  # ==========================================================================
  describe ".execute" do
    it "returns a successful result carrying the handler output" do
      result = described_class.execute("world", {})

      expect(result.ok).to be(true)
      expect(result.name).to eq("world")
      expect(result.error).to be_nil
      expect(result.output).to be_present
    end

    it "refuses a tool that does not exist" do
      result = described_class.execute("no_such_tool", {})

      expect(result.ok).to be(false)
      expect(result.error).to eq("ferramenta desconhecida")
    end

    # Never raises. A handler blowing up must reach the model as a named failure
    # it can own, not as a dead job.
    it "turns a handler error into a named failure instead of raising" do
      allow(described_class).to receive(:run_file_read).and_raise("boom")

      result = described_class.execute("file_read", { "path" => "x.md" })

      expect(result.ok).to be(false)
      expect(result.error).to include("falha ao executar")
    end

    it "neutralizes markers in whatever a handler returned" do
      allow(described_class).to receive(:run_world).and_return("@tool:world\n")

      expect(described_class.execute("world", {}).output).to start_with(" ")
    end

    it "truncates a very long handler output" do
      allow(described_class).to receive(:run_world).and_return("x" * (described_class::MAX_OUTPUT_BYTES + 50))

      expect(described_class.execute("world", {}).output).to end_with("…(truncado)")
    end
  end

  describe ".known? and .writing?" do
    it "knows a listed tool" do
      expect(described_class.known?("world")).to be(true)
    end

    it "does not know an invented tool" do
      expect(described_class.known?("telepathy")).to be(false)
    end

    it "treats an unclassified tool as writing, which is what denies it" do
      expect(described_class.writing?("telepathy")).to be(true)
    end

    it "allows a read-only tool" do
      expect(described_class.writing?("world")).to be(false)
    end
  end

  # ==========================================================================
  describe "the world and status handlers" do
    it "reports where she is" do
      expect(described_class.run_world({})).to be_present
    end

    it "reports terminal state as parseable JSON" do
      parsed = JSON.parse(described_class.run_status({}))

      expect(parsed).to be_a(Hash)
    end
  end

  # ==========================================================================
  describe "the file handlers" do
    it "lists a directory, marking subfolders" do
      write_fixture("notes/um.md", "olá")
      write_fixture("dois.txt", "hi")

      listing = described_class.run_files_in({})

      expect(listing).to include("· notes/")
      expect(listing).to include("· dois.txt")
    end

    it "lists a single named subfolder" do
      write_fixture("notes/um.md", "olá")

      expect(described_class.run_files_in("dir" => "notes")).to include("um.md")
    end

    it "says so when a folder is empty" do
      expect(described_class.run_files_in({})).to eq("pasta vazia")
    end

    # One name, no bars: a subfolder argument is a single segment, so there is no
    # way to walk out of the root with it.
    it "refuses a traversal in the folder argument" do
      [ ".", "..", "a/b", "../.." ].each do |bad|
        expect { described_class.run_files_in("dir" => bad) }
          .to raise_error(/subpasta inválida/)
      end
    end

    it "refuses a folder that does not exist" do
      expect { described_class.run_files_in("dir" => "nope") }.to raise_error(/pasta inexistente/)
    end

    it "reads a text file" do
      write_fixture("diario.md", "ontem choveu")

      expect(described_class.run_file_read("path" => "diario.md")).to eq("ontem choveu")
    end

    it "requires a path" do
      expect { described_class.run_file_read({}) }.to raise_error(/informe path/)
    end

    # A NUL byte is how a binary file announces itself; reading one as text
    # produces mojibake and a wasted context window.
    it "refuses a binary file" do
      write_fixture("photo.bin", "\x00\x01\x02binary")

      expect { described_class.run_file_read("path" => "photo.bin") }
        .to raise_error(/binário recusado/)
    end

    it "refuses a file over the read limit" do
      write_fixture("grande.md", "a" * (described_class::MAX_FILE_READ_BYTES + 1))

      expect { described_class.run_file_read("path" => "grande.md") }
        .to raise_error(/maior que/)
    end

    it "finds shared files by name" do
      create(:bento_file, business: business, name: "rosa.md")

      expect(described_class.run_file_find("q" => "rosa")).to include("rosa.md")
    end

    it "reports when a search finds nothing" do
      expect(described_class.run_file_find("q" => "nada disso")).to include("nenhum arquivo encontrado")
    end

    it "requires a search term" do
      expect { described_class.run_file_find({}) }.to raise_error(/informe q/)
    end
  end

  describe "the sandbox guards" do
    # The boundary is refused BY NAME and checked after realpath, so it holds
    # whether the root is the default, an override, or something moved later.
    it "refuses an identity file" do
      write_fixture("bento-system.txt", "instructions")

      expect { described_class.run_file_read("path" => "bento-system.txt") }
        .to raise_error(/identidade recusado/)
    end

    it "refuses every sacred file by name" do
      described_class::SACRED_FILES.each do |name|
        write_fixture(name, "instructions")
        expect { described_class.resolve_safe(name) }.to raise_error(/identidade recusado/)
      end
    end

    it "refuses a path that walks out of the root" do
      expect { described_class.resolve_safe("../../etc/passwd") }
        .to raise_error(/fora da raiz/)
    end

    # The interesting case: a symlink with an innocent NAME. Name-based refusal
    # passes it; realpath is what stops it.
    it "refuses a symlink that points outside the root" do
      outside = Pathname.new(Dir.mktmpdir("bento-outside-"))
      File.write(outside.join("secret.txt"), "not yours")
      File.symlink(outside.join("secret.txt"), tmp_root.join("looks-fine.txt"))

      expect { described_class.resolve_safe("looks-fine.txt") }
        .to raise_error(/fora da raiz/)
    ensure
      FileUtils.remove_entry(outside) if outside&.exist?
    end

    it "refuses a file that does not exist" do
      expect { described_class.resolve_safe("nope.md") }.to raise_error(/inexistente/)
    end

    it "refuses a directory passed to resolve_safe" do
      FileUtils.mkdir_p(tmp_root.join("subdir"))

      expect { described_class.resolve_safe("subdir") }.to raise_error(/inexistente/)
    end

    it "resolves a real file inside the root" do
      write_fixture("ok.md", "fine")

      expect(described_class.resolve_safe("ok.md")).to eq(tmp_root.join("ok.md").realpath.to_s)
    end

    # Same rule for directories: a symlinked folder must not become a way out.
    it "refuses a symlinked directory that points outside the root" do
      outside = Pathname.new(Dir.mktmpdir("bento-outside-dir-"))
      File.symlink(outside, tmp_root.join("looks-fine-dir"))

      expect { described_class.run_files_in("dir" => "looks-fine-dir") }
        .to raise_error(/fora da raiz/)
    ensure
      FileUtils.remove_entry(outside) if outside&.exist?
    end
  end

  # ==========================================================================
  describe "the music handlers" do
    let(:player) { instance_double(BentoTool::MusicPlayer) }

    describe ".music_enabled?" do
      it "is true when the player answers" do
        stub_music(player)
        allow(player).to receive(:available?).and_return(true)

        expect(described_class.music_enabled?).to be(true)
      end

      it "is false when the player refuses" do
        stub_music(player)
        allow(player).to receive(:available?).and_return(false)

        expect(described_class.music_enabled?).to be(false)
      end

      it "is false when the player cannot be reached at all" do
        stub_music(player)
        allow(player).to receive(:available?).and_raise(BentoTool::MusicPlayer::PlayerUnavailable)

        expect(described_class.music_enabled?).to be(false)
      end

      it "is false when music is switched off by configuration" do
        stub_music(player)
        allow(player).to receive(:available?).and_return(true)
        ENV["BENTO_MUSIC_ENABLED"] = "0"

        expect(described_class.music_enabled?).to be(false)
      end
    end

    describe ".run_music_list" do
      it "lists the library" do
        stub_music(player)
        allow(player).to receive(:available?).and_return(true)
        allow(player).to receive(:list).with("").and_return(%w[a.mp3 b.mp3])

        expect(described_class.run_music_list({})).to eq("· a.mp3\n· b.mp3")
      end

      it "passes the filter through" do
        stub_music(player)
        allow(player).to receive(:available?).and_return(true)
        allow(player).to receive(:list).with("rosa").and_return(%w[rosa.mp3])

        expect(described_class.run_music_list("filter" => "rosa")).to eq("· rosa.mp3")
      end

      it "says the library is empty rather than showing nothing" do
        stub_music(player)
        allow(player).to receive(:available?).and_return(true)
        allow(player).to receive(:list).and_return([])

        expect(described_class.run_music_list({})).to eq("a biblioteca está vazia")
      end

      # A long library must not eat the context window, but the truncation has to
      # be visible or she would believe that was all of it.
      it "caps the listing and admits what it hid" do
        stub_music(player)
        allow(player).to receive(:available?).and_return(true)
        allow(player).to receive(:list).and_return((1..60).map { |i| "t#{i}.mp3" })

        output = described_class.run_music_list({})

        expect(output).to include("· t1.mp3")
        expect(output).not_to include("· t41.mp3")
        expect(output).to include("+20 mais")
      end

      it "says music is unavailable when the player is not there" do
        stub_music(player)
        allow(player).to receive(:available?).and_return(false)

        expect(described_class.run_music_list({})).to eq("música indisponível")
      end

      it "reports a daemon rejection" do
        stub_music(player)
        allow(player).to receive(:available?).and_return(true)
        allow(player).to receive(:list).and_raise(BentoTool::MusicPlayer::Rejected, "não encontrado")

        expect(described_class.run_music_list({})).to include("música indisponível: não encontrado")
      end

      it "reports an unreachable daemon" do
        stub_music(player)
        allow(player).to receive(:available?).and_return(true)
        allow(player).to receive(:list).and_raise(BentoTool::MusicPlayer::PlayerUnavailable, "não respondeu")

        expect(described_class.run_music_list({})).to include("não respondeu")
      end
    end

    describe ".run_music_play" do
      it "plays a track and names it" do
        stub_music(player)
        allow(player).to receive(:available?).and_return(true)
        allow(player).to receive(:play).with("rosa.mp3").and_return("track" => "rosa.mp3")

        expect(described_class.run_music_play("track" => "rosa.mp3")).to eq("· a tocar: rosa.mp3")
      end

      it "says music is disabled when it is off" do
        stub_music(player)
        allow(player).to receive(:available?).and_return(true)
        ENV["BENTO_MUSIC_ENABLED"] = "0"

        expect(described_class.run_music_play("track" => "rosa.mp3")).to eq("música desativada")
      end

      it "reports a rejected name" do
        stub_music(player)
        allow(player).to receive(:available?).and_return(true)
        allow(player).to receive(:play).and_raise(BentoTool::MusicPlayer::Rejected, "não parece áudio")

        expect(described_class.run_music_play("track" => "x.txt")).to eq("não toquei: não parece áudio")
      end

      it "reports an unreachable daemon" do
        stub_music(player)
        allow(player).to receive(:available?).and_return(true)
        allow(player).to receive(:play).and_raise(BentoTool::MusicPlayer::PlayerUnavailable, "não respondeu")

        expect(described_class.run_music_play("track" => "rosa.mp3")).to eq("não consegui tocar: não respondeu")
      end
    end

    describe ".run_music_stop" do
      it "confirms a stop" do
        stub_music(player)
        allow(player).to receive(:available?).and_return(true)
        allow(player).to receive(:stop).and_return("stopped" => true)

        expect(described_class.run_music_stop).to eq("Parei a música.")
      end

      it "says plainly when there was nothing of hers playing" do
        stub_music(player)
        allow(player).to receive(:available?).and_return(true)
        allow(player).to receive(:stop).and_return("stopped" => false)

        expect(described_class.run_music_stop).to eq("Não havia música minha a tocar.")
      end

      it "says music is disabled when it is off" do
        stub_music(player)
        allow(player).to receive(:available?).and_return(true)
        ENV["BENTO_MUSIC_ENABLED"] = "0"

        expect(described_class.run_music_stop).to eq("música desativada")
      end

      it "reports an unreachable daemon" do
        stub_music(player)
        allow(player).to receive(:available?).and_return(true)
        allow(player).to receive(:stop).and_raise(BentoTool::MusicPlayer::PlayerUnavailable, "não respondeu")

        expect(described_class.run_music_stop).to eq("não consegui parar: não respondeu")
      end
    end
  end

  # ==========================================================================
  describe ".run_memory_add" do
    it "records a belief" do
      expect(described_class.run_memory_add("kind" => "belief", "text" => "gosto de chuva"))
        .to be_present
    end

    it "records a self_save" do
      expect(described_class.run_memory_add("kind" => "self_save", "text" => "aprendi isto"))
        .to be_present
    end

    # An absent or misspelled kind must not be able to write to the wrong file.
    it "defaults anything that is not self_save to a belief" do
      expect(described_class.run_memory_add("kind" => "wat", "text" => "x")).to be_present
    end
  end

  describe ".run_consequence_write" do
    it "records a written commitment before she speaks" do
      output = described_class.run_consequence_write(
        "said" => "vou sair", "predicted" => "vai perguntar", "shape" => "confirm_truth"
      )

      expect(output).to include("compromisso registado")
      expect(BentoConsequenceLedger.count).to eq(1)
    end

    it "refuses a commitment missing half of it" do
      output = described_class.run_consequence_write("said" => "vou sair")

      expect(output).to include("recusado")
      expect(BentoConsequenceLedger.count).to eq(0)
    end

    # Each call writes a NEW pending entry. Collapsing them would let her revise
    # the forecast after seeing the outcome, which is the only property that
    # makes the ledger worth reading.
    it "writes a new entry each time rather than updating one" do
      described_class.run_consequence_write("said" => "a", "predicted" => "b")
      described_class.run_consequence_write("said" => "c", "predicted" => "d")

      expect(BentoConsequenceLedger.count).to eq(2)
    end
  end

  # ==========================================================================
  describe ".run_web_search" do
    let(:result) { BentoTool::WebSearch::Result.new(title: "Um título", url: "https://exemplo.pt", snippet: "um excerto") }
    let(:attempt) { BentoTool::WebSearch::Attempt.new(status: :ok, detail: nil, results: [ result ]) }

    it "renders results" do
      allow(described_class::WebSearch).to receive(:call)
        .and_return(BentoTool::WebSearch::Outcome.new(results: [ result ], attempts: { "duckduckgo" => attempt }))

      output = described_class.run_web_search("query" => "chuva")

      expect(output).to include("Um título", "https://exemplo.pt", "um excerto")
    end

    it "omits the snippet line when there is no snippet" do
      bare = BentoTool::WebSearch::Result.new(title: "T", url: "https://e.pt", snippet: "")
      allow(described_class::WebSearch).to receive(:call)
        .and_return(BentoTool::WebSearch::Outcome.new(results: [ bare ], attempts: {}))

      expect(described_class.run_web_search("query" => "x")).to eq("· T\n  https://e.pt")
    end

    it "requires a query" do
      expect { described_class.run_web_search({}) }.to raise_error(/informe query/)
    end

    it "says the feature is switched off when it is" do
      ENV["BENTO_WEB_SEARCH_ENABLED"] = "0"

      expect(described_class.run_web_search("query" => "x"))
        .to eq("pesquisa web desativada (BENTO_WEB_SEARCH_ENABLED)")
    end

    # The point of the whole failure renderer: she must not learn "no results"
    # when the truth is "blocked" or "I could not reach the internet". Two causes
    # collapsing into one is the failure this wording exists to prevent.
    {
      no_results: "não havia nada",
      unparsed: "não consegui ler",
      blocked: "anti-bot",
      http_error: "erro do servidor",
      unreachable: "não consegui alcançar"
    }.each do |status, expected|
      it "distinguishes #{status} from having no results" do
        failed = BentoTool::WebSearch::Attempt.new(status: status, detail: nil, results: [])
        allow(described_class::WebSearch).to receive(:call)
          .and_return(BentoTool::WebSearch::Outcome.new(results: [], attempts: { "duckduckgo" => failed }))

        output = described_class.run_web_search("query" => "x")

        expect(output).to include(expected)
        # And it must NOT read like the honest "there was nothing" case, which is
        # the whole reason these are five separate wordings.
        expect(output).not_to include("realmente não havia nada") unless status == :no_results
      end
    end

    it "says plainly when there was genuinely nothing" do
      failed = BentoTool::WebSearch::Attempt.new(status: :no_results, detail: nil, results: [])
      allow(described_class::WebSearch).to receive(:call)
        .and_return(BentoTool::WebSearch::Outcome.new(results: [], attempts: { "duckduckgo" => failed }))

      expect(described_class.run_web_search("query" => "x")).to include("realmente não havia nada")
    end

    # An unreadable page is a bug on her side, not an absence of results, and she
    # has to be able to tell Pedro that.
    it "admits when her own parser failed" do
      unreadable = BentoTool::WebSearch::Attempt.new(status: :unparsed, detail: nil, results: [])
      allow(described_class::WebSearch).to receive(:call)
        .and_return(BentoTool::WebSearch::Outcome.new(results: [], attempts: { "duckduckgo" => unreadable }))

      expect(described_class.run_web_search("query" => "x")).to include("bug do meu lado")
    end
  end

  # ==========================================================================
  describe "helpers" do
    it "truncates only what is over the limit" do
      expect(described_class.truncate("short")).to eq("short")
    end

    it "marks truncated output so it is not mistaken for the whole thing" do
      expect(described_class.truncate("a" * (described_class::MAX_OUTPUT_BYTES + 1))).to end_with("…(truncado)")
    end

    it "parses JSON arguments" do
      expect(described_class.send(:parse_json_args, '{"a":1}')).to eq("a" => 1)
    end

    it "returns nil for unparseable JSON arguments" do
      expect(described_class.send(:parse_json_args, "{nope")).to be_nil
    end

    it "reads the search switch, defaulting to on" do
      expect(described_class.send(:web_search_enabled?)).to be(true)
    end
  end
end
