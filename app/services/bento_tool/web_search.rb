# frozen_string_literal: true

require "net/http"
require "uri"
require "cgi"
require "base64"

class BentoTool
  # Minimal HTML-search scraper for the @tool:web_search surface. The container
  # has plain internet (verified at runtime), so search is viable: DDG Lite
  # answers with real results once a browser User-Agent is sent, and Bing's
  # static HTML is the fallback. Both are static-HTML, no JS. The transport is
  # injectable so specs never touch the network; a source that fails (non-2xx,
  # challenge, no results) is skipped and the others get a chance — a total
  # miss reports "sem resultados" rather than raising, so Bento can say the
  # truth and move on.
  class WebSearch
    BING_URL = "https://www.bing.com/search"
    DDG_LITE_URL = "https://lite.duckduckgo.com/lite/"
    TIMEOUT = 12
    LIMIT = 5

    Result = Data.define(:title, :url, :snippet)

    def self.call(query, transport: nil)
      results = source_results(:ddg, query, transport) + source_results(:bing, query, transport)
      results.uniq { |result| result.url }.first(LIMIT)
    end

    def self.source_results(source, query, transport)
      html = html_for(source, query, transport)
      source == :bing ? parse_bing(html) : parse_ddg(html)
    rescue StandardError
      []
    end

    def self.html_for(source, query, transport)
      uri = URI.parse(source == :bing ? BING_URL : DDG_LITE_URL)
      uri.query = URI.encode_www_form(q: query)
      fetch(uri, transport)
    end

    def self.fetch(uri, transport)
      response = (transport || default_transport).call(uri)
      raise "HTTP #{response.code}" unless response.code.to_i.between?(200, 299)

      response.body.to_s.encode("UTF-8", invalid: :replace, undef: :replace)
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
         .gsub("\u00A0", " ")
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
