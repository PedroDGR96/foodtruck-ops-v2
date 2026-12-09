require "rails_helper"

RSpec.describe BentoTool::WebSearch do
  let(:bing_html) do
    <<~HTML
      <ol id="b_results">
        <li class="b_algo" data-id="1">
          <h2><a href="https://www.bing.com/ck/a?a=1&amp;u=a1aHR0cHM6Ly9leGVtcGxvLm9yZy9wb2Rhci10b21hdGU&amp;ntb=1">Como podar tomate</a></h2>
          <div class="b_caption"><p>Corte os rebentos <b>da axila</b> com a mão.</p></div>
        </li>
        <li class="b_algo" data-id="2">
          <h2><a href="https://exemplo.org/regar">Regar tomate</a></h2>
          <div class="b_caption"><p>De manhã, na base.</p></div>
        </li>
      </ol>
    HTML
  end

  def transport_for(code, body)
    ->(_uri) { Struct.new(:code, :body).new(code, body) }
  end

  it "converte a lista do Bing em resultados, decodificando o redirect" do
    results = described_class.call("podar tomate", transport: transport_for("200", bing_html)).results

    expect(results.size).to eq(2)
    expect(results.first.title).to eq("Como podar tomate")
    expect(results.first.url).to eq("https://exemplo.org/podar-tomate")
    expect(results.first.snippet).to include("axila")
    expect(results.last.url).to eq("https://exemplo.org/regar")
  end

  it "limita a LIMIT resultados" do
    blocks = (1..7).map do |i|
      "<li class=\"b_algo\"><h2><a href=\"https://x/#{i}\">t#{i}</a></h2>" \
        "<div class=\"b_caption\"><p>s</p></div></li>"
    end.join
    results = described_class.call("q", transport: transport_for("200", "<ol>#{blocks}</ol>")).results

    expect(results.size).to eq(described_class::LIMIT)
  end

  it "escapa HTML e normaliza espaços de título e trecho" do
    body = "<li class=\"b_algo\"><h2><a href=\"https://x\">a&nbsp;b</a></h2>" \
           "<div class=\"b_caption\"><p>linha\n  <b>nova</b></p></div></li>"
    results = described_class.call("q", transport: transport_for("200", body)).results

    expect(results.first.title).to eq("a b")
    expect(results.first.snippet).to eq("linha nova")
  end

  it "parseia o markup real do DDG lite e decodifica o redirector /l/" do
    real_html = <<~HTML
      <td>
        <a rel="nofollow" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fpt.wikihow.com%2FPodar-Tomates&amp;rut=abc" class='result-link'>Como Podar Tomates</a>
        <td class='result-snippet'>Pode no <b>verão</b>.</td>
      </td>
    HTML

    results = described_class.call("q", transport: transport_for("200", real_html)).results

    expect(results.size).to eq(1)
    expect(results.first.url).to eq("https://pt.wikihow.com/Podar-Tomates")
    expect(results.first.title).to eq("Como Podar Tomates")
    expect(results.first.snippet).to eq("Pode no verão.")
  end

  it "cai para o Bing quando o DDG lite não devolve resultados" do
    bing_html = "<li class=\"b_algo\"><h2><a href=\"https://exemplo.org/y\">achado no bing</a></h2>" \
                "<div class=\"b_caption\"><p>trecho</p></div></li>"
    seen = []
    transport = lambda do |uri|
      seen << uri.host
      if uri.host == "lite.duckduckgo.com"
        Struct.new(:code, :body).new("200", "<div class=\"results--main\"></div>")
      else
        Struct.new(:code, :body).new("200", bing_html)
      end
    end

    results = described_class.call("q", transport: transport).results

    expect(seen).to match_array(%w[lite.duckduckgo.com www.bing.com])
    expect(results.size).to eq(1)
    expect(results.first.title).to eq("achado no bing")
  end

  # CHANGED 2026-07-28. This used to assert an empty array, which WAS the bug: a
  # refusal and an empty result set were the same value, so Bento could not tell
  # them apart. The Outcome now carries the reason.
  it "reporta http_error quando o transporte nao responde 2xx" do
    outcome = described_class.call("q", transport: transport_for("403", "denied"))

    expect(outcome.results).to eq([])
    expect(outcome.attempts.values.map(&:status).uniq).to eq([ :http_error ])
    expect(outcome.attempts[:ddg].detail).to include("403")
  end

  it "distingue nada-encontrado de pagina-que-nao-percebi" do
    tiny = ->(_uri) { Struct.new(:code, :body).new("200", "<html></html>") }
    empty = described_class.call("q", transport: tiny)
    expect(empty.results).to eq([])
    expect(empty.attempts[:ddg].status).to eq(:no_results)

    # A large page with no matching links means the PARSER is stale, not the web.
    big_body = "<html>" + ("x" * described_class::MIN_PARSABLE_BYTES) + "</html>"
    big = ->(_uri) { Struct.new(:code, :body).new("200", big_body) }
    stale = described_class.call("q", transport: big)
    expect(stale.results).to eq([])
    expect(stale.attempts[:ddg].status).to eq(:unparsed)
    expect(stale.attempts[:ddg].detail).to include("formato")
  end

  # REGRESSION 2026-07-28. A marker used to be treated as proof of a block on
  # its own, checked before the body was parsed at all. So an ordinary results
  # page that merely mentioned a captcha lost every result and Bento was told
  # the engine had refused her -- when captcha was the topic.
  it "não descarta resultados só porque a página menciona um marcador de bloqueio" do
    # Real DDG Lite markup, two genuine results, one of which is ABOUT captchas.
    html = <<~HTML
      <td>
        <a rel="nofollow" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fexemplo.org%2Fcaptcha&amp;rut=abc" class='result-link'>Como funcionam os captchas</a>
        <td class='result-snippet'>Um guia.</td>
      </td>
      <td>
        <a rel="nofollow" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fexemplo.org%2F2&amp;rut=def" class='result-link'>Outro resultado real</a>
        <td class='result-snippet'>Outro.</td>
      </td>
    HTML
    transport = ->(_uri) { Struct.new(:code, :body).new("200", html) }
    outcome = described_class.call("captcha", transport: transport)

    expect(outcome.results.size).to eq(2)
    expect(outcome.attempts[:ddg].status).to eq(:ok)
  end

  it "ainda trata o marcador como bloqueio quando não há mesmo resultados" do
    challenge = "<html><body>Are you a robot? captcha challenge-form</body></html>"
    transport = ->(_uri) { Struct.new(:code, :body).new("200", challenge) }
    outcome = described_class.call("q", transport: transport)

    expect(outcome.results).to eq([])
    expect(outcome.attempts[:ddg].status).to eq(:blocked)
  end

  it "distingue um bloqueio anti-bot de uma busca vazia" do
    challenge = "<html><body>Are you a robot? captcha</body></html>"
    transport = ->(_uri) { Struct.new(:code, :body).new("200", challenge) }
    outcome = described_class.call("q", transport: transport)

    expect(outcome.results).to eq([])
    expect(outcome.attempts[:ddg].status).to eq(:blocked)
  end

  it "distingue a internet inacessivel de uma busca vazia" do
    transport = ->(_uri) { raise Errno::ECONNREFUSED }
    outcome = described_class.call("q", transport: transport)

    expect(outcome.results).to eq([])
    expect(outcome.attempts[:ddg].status).to eq(:unreachable)
    expect(outcome.attempts[:ddg].detail).to include("ECONNREFUSED")
  end

  it "usa o transporte padrão (Net::HTTP) quando nenhum é injetado" do
    fake = Class.new do
      attr_accessor :open_timeout, :read_timeout, :write_timeout, :use_ssl

      def request(_request)
        Struct.new(:code, :body).new("200", "<html></html>")
      end
    end.new
    allow(Net::HTTP).to receive(:new).and_return(fake)

    expect(described_class.call("q").results).to eq([])
  end

  it "mantém o href bruto quando o redirect do Bing não pode ser decodificado" do
    body = "<li class=\"b_algo\"><h2><a href=\"https://www.bing.com/ck/a?u=nao-base64\">t</a></h2>" \
           "<div class=\"b_caption\"><p>s</p></div></li>"

    results = described_class.call("q", transport: transport_for("200", body)).results

    expect(results.first.url).to eq("https://www.bing.com/ck/a?u=nao-base64")
  end

  it "mantém o href bruto quando a URL não pôde ser parseada" do
    body = "<li class=\"b_algo\"><h2><a href=\"http://[quebrada\">t</a></h2>" \
           "<div class=\"b_caption\"><p>s</p></div></li>"

    results = described_class.call("q", transport: transport_for("200", body)).results

    expect(results.first.url).to eq("http://[quebrada")
  end
end
