require "json"
require "net/http"

# Port of the retired Python daemon's `_detect_lang`: picks the espeak-ng module
# language for a reply by counting Portuguese/English function words and
# accented characters. Mirrors the daemon's detector line-for-line in behavior.
module BentoTts
  PT_WORDS = %w[
    de da do das dos que não nao uma um para pra com você voce é e em sim
    sou estou está esta minha meu meus te como mas ela ele isso isto aqui sera vamos foi
    agora quando muito tempo tudo bom boa bem obrigada obrigado porque talvez desse tanto
    esta esse essa nosso nos seus nossas tinha estava estão estamos fazer disse por
  ].freeze

  EN_WORDS = %w[
    the this that and for with have has you your are is it's i i'm don't do
    not just what when how about want know like would can could think feel need right good
    thanks sorry wait really yes no okay yeah let's we if there think it just very little
    always never something someone make made keep keep coming
  ].freeze

  DIACRITICS = "ãõçáéíóúâêôàÃÕÇÁÉÍÓÚÂÊÔÀ".chars.freeze

  # Python's str.strip(".,!?;:\"'()[]-*_") equivalent: any run of these chars
  # at either edge is removed (repetitively) before a token is counted.
  EDGE_PUNCTUATION = Regexp.escape(".,!?;:\"'()[]-*_").freeze

  # Env names for the per-language, per-gender neural TTS endpoints (host
  # piper daemons). The gendered key is preferred; the generic per-language key
  # is a fallback for setups that run a single voice. When none is set,
  # synthesis falls back to the in-container espeak-ng.
  PT_URL_ENV = "TTS_PT_URL".freeze
  EN_URL_ENV = "TTS_EN_URL".freeze
  PT_FEMALE_URL_ENV = "TTS_PT_F_URL".freeze
  PT_MALE_URL_ENV = "TTS_PT_M_URL".freeze
  EN_FEMALE_URL_ENV = "TTS_EN_F_URL".freeze
  EN_MALE_URL_ENV = "TTS_EN_M_URL".freeze

  # Profiles that always get a female voice (Pedro's owner account); everyone
  # else defaults to male. Extra emails can be appended with BENTO_FEMALE_EMAILS
  # (comma-separated), applied case-insensitively.
  FEMALE_PROFILES = %w[pedro@bentolocal.local].freeze
  FEMALE_EMAILS_ENV = "BENTO_FEMALE_EMAILS".freeze

  TTS_OPEN_TIMEOUT = 0.5
  TTS_READ_TIMEOUT = 10

  module_function

  def detect_lang(text)
    words = text.to_s.downcase.split
                      .filter_map { |token| token.gsub(/\A[#{EDGE_PUNCTUATION}]+|[#{EDGE_PUNCTUATION}]+\z/, "").presence }
    return "en-US" if words.empty?

    accents = text.to_s.chars.count { |char| DIACRITICS.include?(char) }
    pt = words.count { |word| PT_WORDS.include?(word) }
    en = words.count { |word| EN_WORDS.include?(word) }
    (pt > en || accents >= 2) ? "pt-BR" : "en-US"
  end

  # Synthesize text to a WAV byte string. Prefers the neural TTS daemon for the
  # detected language and requested voice (male by default), and falls back to
  # the container's espeak-ng on service absence or failure so replies are
  # never silenced.
  def synthesize(text, speed: 160, voice: :male)
    text = text.to_s
    lang = detect_lang(text)
    url = service_url(lang, voice)
    url ? synthesize_via_service(url, text) : espeak_synthesize(text, lang, speed)
  rescue Timeout::Error, Errno::ECONNREFUSED, Errno::EHOSTUNREACH, SocketError
    espeak_synthesize(text, lang, speed)
  end

  # Maps a usable account email to the voice it should hear: female for the
  # profiles in FEMALE_PROFILES (plus any BENTO_FEMALE_EMAILS), male otherwise.
  def voice_for(email)
    email = email.to_s.downcase
    female = FEMALE_PROFILES.include?(email) ||
             ENV.fetch(FEMALE_EMAILS_ENV, "").split(",").map(&:strip).map(&:downcase).include?(email)
    female ? :female : :male
  end

  def service_url(lang, voice = :male)
    gendered = ENV.fetch(gendered_url_env(lang, voice), "")
    url = gendered.presence || ENV.fetch(lang == "pt-BR" ? PT_URL_ENV : EN_URL_ENV, "")
    url.presence
  end

  def gendered_url_env(lang, voice)
    if lang == "pt-BR"
      voice == :female ? PT_FEMALE_URL_ENV : PT_MALE_URL_ENV
    else
      voice == :female ? EN_FEMALE_URL_ENV : EN_MALE_URL_ENV
    end
  end

  # POST the plain text to the piper daemon; returns the raw WAV byte string.
  def synthesize_via_service(url, text)
    uri = URI(url)
    request = Net::HTTP::Post.new(uri)
    request["Content-Type"] = "application/json"
    request.body = JSON.generate("text" => text)
    response = Net::HTTP.start(uri.hostname, uri.port, open_timeout: TTS_OPEN_TIMEOUT, read_timeout: TTS_READ_TIMEOUT) do |http|
      http.request(request)
    end
    return nil unless (200...300).cover?(response.code.to_i)

    wav = response.body
    wav.presence
  end

  # espeak-ng fallback (in-container), same pt-BR/female3 voice the retired
  # daemon used for host speakers. Dispatches to whatever ESPEAK_BIN points at
  # (defaults to the system espeak-ng) so specs can stub a trivial renderer and
  # a missing binary degrades to nil instead of raising.
  def espeak_synthesize(text, lang, speed)
    output = IO.popen(
      [ espeak_bin, "-m", "-v", "#{lang}+f3", "-s", speed.to_s, "--stdout", text ],
      "rb", err: File::NULL
    ) { |io| io.read }
    output.nil? || output.empty? ? nil : output
  rescue SystemCallError
    nil
  end

  def espeak_bin
    ENV.fetch("ESPEAK_BIN", "espeak-ng")
  end
end
