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

  # Synthesize text to a WAV byte string via the container's espeak-ng using
  # the same pt-BR/female3 voice the retired daemon used for host speakers.
  # Dispatches to whatever ESPEAK_BIN points at (defaults to the system
  # espeak-ng) so specs can stub a trivial renderer and a missing binary
  # degrades to nil instead of raising.
  def synthesize(text, speed: 160)
    lang = detect_lang(text.to_s)
    output = IO.popen(
      [ espeak_bin, "-m", "-v", "#{lang}+f3", "-s", speed.to_s, "--stdout", text.to_s ],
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
