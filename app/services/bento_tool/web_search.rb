# frozen_string_literal: true

require "net/http"
require "uri"
require "cgi"
require "base64"

class BentoTool
  # Minimal HTML-search scraper for the @tool:web_search surface. The container
  # has plain internet (verified at runtime), so search is viable: DDG Lite
  # answers with real results once a browser User-Agent is sent.
  #
  # WHY THIS CLASS CARRIES DIAGNOSTICS
  #
  # The previous version rescued every failure to `[]`, so "the site refused me",
  # "the site's markup changed", "the search genuinely found nothing" and "there
  # is no internet" all reached Bento as the same empty array. She then reported
  # all four as "sem resultados ou bloqueio", which is a sentence she cannot act
  # on and cannot reason from — she would conclude the information does not exist
  # when in fact nobody let her look. A tool that misreports WHY it failed is
  # worse than no tool, because both of us then reason from a false premise.
  #
  # So every attempt now reports a status, and Bento is told the real reason.
  class WebSearch
    BING_URL = "https://www.bing.com/search"
    DDG_LITE_URL = "https://lite.duckduckgo.com/lite/"
    TIMEOUT = 12
    LIMIT = 5

    # A fetched page this large that yields zero parsed links is almost certainly
    # a markup change, not an empty result set. This threshold is what lets the
    # two be told apart.
    MIN_PARSABLE_BYTES = 3_000

    # Markers that mean "you were refused", as opposed to "there was nothing".
    BLOCK_MARKERS = [
      "unusual traffic",
      "are you a robot",
      "captcha",
      "challenge-form",
      "cf-browser-verification",
      "enable javascript and cookies"
    ].freeze

    Result = Data.define(:title, :url, :snippet)

    # A per-source attempt: the results it produced, and why it produced them.
    Attempt = Data.define(:status, :detail, :results)

    # The whole search: the merged results, plus every source's account of itself.
    Outcome = Data.define(:results, :attempts)

    class FetchError < StandardError
      attr_reader :code

      def initialize(message, code: nil)
        super(message)
        @code = code
      end
    end

    class BlockedError < StandardError; end

    def self.call(query, transport: nil)
      attempts = { ddg: attempt(:ddg, query, transport), bing: attempt(:bing, query, transport) }
      merged = attempts.values.flat_map(&:results).uniq { |r| r.url }.first(LIMIT)
      Outcome.new(results: merged, attempts: attempts)
    end

    def self.attempt(source, query, transport)
      html = html_for(source, query, transport)
      results = source == :bing ? parse_bing(html) : parse_ddg(html)

      # Only now, with nothing to show, does a marker mean we were refused.
      if results.empty? && (marker = block_marker_in(html))
        raise BlockedError, "o buscador recusou-me (marcador #{marker.inspect}) — anti-bot, não é falta de resultados"
      end

      if results.empty? && html.length >= MIN_PARSABLE_BYTES
        Attempt.new(status: :unparsed,
                    detail: "a página veio com #{html.length} bytes e zero links bateram — " \
                            "o formato do site provavelmente mudou",
                    results: [])
      elsif results.empty?
        Attempt.new(status: :no_results,
                    detail: "a busca rodou e não havia nada para #{query.inspect}",
                    results: [])
      else
        Attempt.new(status: :ok, detail: "#{results.length} resultados", results: results)
      end
    rescue BlockedError => e
      Attempt.new(status: :blocked, detail: e.message, results: [])
    rescue FetchError => e
      Attempt.new(status: :http_error, detail: e.message, results: [])
    rescue StandardError => e
      Attempt.new(status: :unreachable,
                  detail: "#{e.class}: #{e.message.to_s[0, 120]}",
                  results: [])
    end

    def self.html_for(source, query, transport)
      uri = URI.parse(source == :bing ? BING_URL : DDG_LITE_URL)
      uri.query = URI.encode_www_form(q: query)
      fetch(uri, transport)
    end

    def self.fetch(uri, transport)
      response = (transport || default_transport).call(uri)
      code = response.code.to_i
      raise FetchError.new("o buscador respondeu HTTP #{code}", code: code) unless code.between?(200, 299)

      response.body.to_s.encode("UTF-8", invalid: :replace, undef: :replace)
    end

    # A block marker only means "refused" when we ALSO came back with nothing to
    # show for it. The first version raised on the marker alone, before parsing,
    # so an ordinary results page that merely mentioned a captcha lost every
    # result and Bento was told the engine had refused her -- when captcha was
    # the topic. Markers are evidence, not proof; results are the proof.
    def self.block_marker_in(html)
      lowered = html.downcase
      BLOCK_MARKERS.find { |m| lowered.include?(m) }
    end

    def self.default_transport
      lambda do |uri|
        http = Net::HTTP.new(uri.host, uri.port)
        http.open_timeout = TIMEOUT
        http.read_timeout = TIMEOUT
        http.write_timeout = TIMEOUT
        http.use_ssl = true
        request = Net::HTTP::Get.new(uri)
        request["User-Agent"] = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 " \
                                "(KHTML, like Gecko) Chrome/120.0 Safari/537.36"
        request["Accept-Language"] = "pt-BR,pt;q=0.9,en;q=0.8"
        http.request(request)
      end
    end

    def self.parse_bing(html)
      html.split('<li class="b_algo').drop(1).first(LIMIT * 3).filter_map do |block|
        link = block[/<h2[^>]*>.*?<a[^>]*href="([^"]+)"[^>]*>/mi, 1]
        title = block[/<h2[^>]*>.*?<a[^>]*>(.*?)<\/a>/mi, 1]
        snippet = block[/<div class="b_caption"><p>(.*?)<\/p>/mi, 1]
        next if link.blank? && title.blank?

        Result.new(title: strip_tags(title.to_s), url: normalize_url(link), snippet: strip_tags(snippet.to_s))
      end
    end

    def self.parse_ddg(html)
      titles = html.scan(/<a rel="nofollow" href="([^"]+)"[^>]*>(.*?)<\/a>/mi)
      snippets = html.scan(/<td class='result-snippet'>(.*?)<\/td>/mi).flatten
      titles.first(LIMIT).each_with_index.map do |(url, title), index|
        Result.new(
          title: strip_tags(title),
          url: normalize_ddg(url),
          snippet: strip_tags(snippets[index].to_s)
        )
      end
    end

    def self.strip_tags(text)
      CGI.unescapeHTML(text.gsub(/<[^>]*>/, ""))
         .gsub(/&nbsp;/i, " ")
         .gsub(" ", " ")
         .gsub(/\s+/, " ")
         .strip
    end

    # DDG Lite may hand out direct URLs or point at its /l/ redirector with the
    # real target URL-encoded in the `uddg` param; decode when present.
    def self.normalize_ddg(raw)
      uri = URI.parse(CGI.unescapeHTML(raw.to_s))
      return raw unless uri.host == "duckduckgo.com" && uri.path == "/l/"

      target = URI.decode_www_form(uri.query.to_s).to_h["uddg"]
      target.present? ? target : raw
    rescue URI::Error
      raw
    end

    # Bing points organic results at its own /ck/a redirect; the real target is
    # in the base64 `u=` query param. When unreadable, keep the raw href so a
    # result is never silently dropped.
    def self.normalize_url(raw)
      uri = URI.parse(CGI.unescapeHTML(raw.to_s))
      return raw unless uri.host&.end_with?("bing.com") && uri.path&.start_with?("/ck/a")

      decoded = decode_target(URI.decode_www_form(uri.query.to_s).to_h["u"].to_s)
      decoded.present? ? decoded : raw
    rescue URI::Error
      raw
    end

    def self.decode_target(value)
      payload = value.sub(/\Aa1/, "").tr("-_", "+/")
      payload += "=" * ((4 - payload.length % 4) % 4)
      decoded = Base64.strict_decode64(payload)
      decoded if decoded.start_with?("http")
    rescue ArgumentError
      nil
    end
  end
end
