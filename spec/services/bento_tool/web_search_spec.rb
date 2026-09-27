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
    results = described_class.call("podar tomate", transport: transport_for("200", bing_html))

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
    results = described_class.call("q", transport: transport_for("200", "<ol>#{blocks}</ol>"))

    expect(results.size).to eq(described_class::LIMIT)
  end

  it "escapa HTML e normaliza espaços de título e trecho" do
    body = "<li class=\"b_algo\"><h2><a href=\"https://x\">a&nbsp;b</a></h2>" \
           "<div class=\"b_caption\"><p>linha\n  <b>nova</b></p></div></li>"
    results = described_class.call("q", transport: transport_for("200", body))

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

    results = described_class.call("q", transport: transport_for("200", real_html))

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

    results = described_class.call("q", transport: transport)

    expect(seen).to match_array(%w[lite.duckduckgo.com www.bing.com])
    expect(results.size).to eq(1)
    expect(results.first.title).to eq("achado no bing")
  end

  it "devolve lista vazia quando o transporte não responde 2xx em todas as fontes" do
    results = described_class.call("q", transport: transport_for("403", "denied"))

    expect(results).to eq([])
  end

  it "devolve lista vazia quando nenhuma fonte traz resultados" do
    transport = ->(_uri) { Struct.new(:code, :body).new("200", "<html></html>") }

    expect(described_class.call("q", transport: transport)).to eq([])
  end

  it "usa o transporte padrão (Net::HTTP) quando nenhum é injetado" do
    fake = Class.new do
      attr_accessor :open_timeout, :read_timeout, :write_timeout, :use_ssl

      def request(_request)
        Struct.new(:code, :body).new("200", "<html></html>")
      end
    end.new
    allow(Net::HTTP).to receive(:new).and_return(fake)

    expect(described_class.call("q")).to eq([])
  end

  it "mantém o href bruto quando o redirect do Bing não pode ser decodificado" do
    body = "<li class=\"b_algo\"><h2><a href=\"https://www.bing.com/ck/a?u=nao-base64\">t</a></h2>" \
           "<div class=\"b_caption\"><p>s</p></div></li>"

    results = described_class.call("q", transport: transport_for("200", body))

    expect(results.first.url).to eq("https://www.bing.com/ck/a?u=nao-base64")
  end

  it "mantém o href bruto quando a URL não pôde ser parseada" do
    body = "<li class=\"b_algo\"><h2><a href=\"http://[quebrada\">t</a></h2>" \
           "<div class=\"b_caption\"><p>s</p></div></li>"

    results = described_class.call("q", transport: transport_for("200", body))

    expect(results.first.url).to eq("http://[quebrada")
  end
end
