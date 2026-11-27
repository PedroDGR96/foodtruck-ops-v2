require "digest"

class BentoChatController < ApplicationController
  layout "console"

  # The daemon's phone client posts JSON with no CSRF token; this single route
  # matches that API surface. Auth is still enforced via authenticate_user!
  # (session cookie), and create() additionally rejects any non-JSON body with
  # 415, so a form-encoded cross-site POST can never reach the engine. A token
  # check keyed off the console layout's csrf_meta_tags would be the stricter
  # alternative; the 415 gate is kept so curl/daemon clients stay uncomplicated.
  skip_before_action :verify_authenticity_token, only: %i[create transcribe]

  HISTORY_RENDER_LIMIT = 50
  HISTORY_FETCH_LIMIT = 250
  HISTORY_JSON_LIMIT = 60
  DOWNLOAD_CHUNK_BYTES = 64.kilobytes
  TRANSCRIPTION_LIMIT_BYTES = 10.megabytes
  LOOK_MIN_INTERVAL_SECONDS = 30
  LOOK_DEFAULT_INTERVAL_SECONDS = 60
  CHAT_MODES = %w[smart fast].freeze
  DEFAULT_CHAT_MODE = "smart"

  def show
    authorize :bento_chat, :show?

    @theme = current_theme
    @speech_enabled = speech_enabled?
    @stt_enabled = SpeechToText::Registry.enabled?
    @hostname = console_hostname
    @session = console_session
    @status_line = BentoStatus.line
    @covert = covert_mode?
    if covert_mode?
      # Covert "coder" console: blank on every visit — Bento keeps full memory
      # on the model side (recall), but nothing readable is on screen. Audio
      # still plays: the reconcile feed stays open, the client only renders
      # nothing.
      @messages = []
      return
    end
    # Rows are fetched inside the middlewares's tenant block and fully
    # materialized so the view never touches a lazy relation outside tenancy.
    # System rows (injected blocks) do not count toward the ~50 rendered lines:
    # skip them first, then keep the newest 50.
    @messages = BentoMessage.where(created_at: ..Time.current)
                            .reorder(created_at: :desc, id: :desc)
                            .limit(HISTORY_FETCH_LIMIT)
                            .to_a
                            .reverse
                            .reject { |message| message.role == "system" }
                            .last(HISTORY_RENDER_LIMIT)
  end

  # Reconcile source for the console after phone suspension: the browser fetch
  # dies on screen lock while the server keeps generating, so the client
  # re-hydrates from here instead of retrying the POST (which would duplicate
  # rows). Oldest first, no system rows.
  def messages
    authorize :bento_chat, :messages?

    rows = BentoMessage.where.not(role: "system")
                       .where(created_at: ..Time.current)
                       .reorder(created_at: :desc, id: :desc)
                       .limit(HISTORY_JSON_LIMIT)
                       .to_a
                       .reverse
                       .map do |message|
      {
        id: message.id,
        role: message.role,
        content: message.content,
        reasoning_content: message.reasoning_content,
        generation_status: message.generation_status,
        generation_error: message.generation_error.to_s[0, 300],
        original_message_id: message.original_message_id,
        created_at: message.created_at
      }
    end

    render json: rows
  end

  # Runtime snapshot the console bar is built from; the terminal command
  # /status prints this too. Same facts Bento receives in its prompt-time
  # status block.
  def status
    authorize :bento_chat, :status?
    render json: BentoStatus.summary
  end

  # Read-only orientation payload: the "onde estou" facts plus the tool
  # manifest, so the console (and any verifier) can see where Bento believes
  # she is without asking her.
  def world
    authorize :bento_chat, :status?
    render json: BentoWorld.facts.merge("manifest" => BentoTool.manifest, "now" => Time.current.utc.iso8601)
  end

  def create
    authorize :bento_chat, :create?

    return render_unsupported_media_type unless json_request?

    Current.chat_mode = normalized_chat_mode
    text = user_text
    return render(json: { "error" => { "message" => "missing user message" } }, status: :bad_request) if text.blank?

    # Name the fork this message is standing at, so BentoSystemBlock can hand
    # her back her own prior predictions of the same shape. Set before the
    # message is persisted and long before the job runs, so the classifier can
    # never see anything she wrote.
    Current.ledger_shape = BentoForkShape.call(text)

    image = resolve_uploaded_image
    return if performed?

    # Persist the user message first so recall stays durable if the engine dies.
    # An attached image keeps the row text-only (marker prefix) so
    # recall/history/digest keep working; the full image travels only in the
    # engine payload.
    content_to_store = image ? "[imagem: #{image.name}]\n#{text}" : text
    user_message = BentoMessage.create!(
      business: Current.business,
      user: current_user,
      role: "user",
      content: content_to_store,
      generation_status: BentoMessage::GENERATION_QUEUED
    )

    # Close any promise she made before she answered, against his reply that has
    # just landed.
    #
    # This runs HERE, in the request path, and not in BentoPromptJob, and the
    # placement is load-bearing in two ways:
    #
    #   - Ordering: the entry must be checked BEFORE the system block is built
    #     below. The resolver was originally called from the job, but the payload
    #     is assembled in the controller and handed to Sidekiq already rendered --
    #     so closing the entry afterwards could never reach the recall she reads
    #     this turn. Every entry was therefore shown to her one reply late, which
    #     is exactly one reply too late for the turn where she was contradicted.
    #   - Falsifiability: this still runs before she generates anything, so the
    #     record she reads was written before she could see this turn's outcome.
    #
    # Idempotent: with no pending entry it is a single scoped read.
    BentoConsequenceLedgerResolver.call(business_id: Current.business_id, user_message: user_message)

    # Bounded window: the last 20 verbatim user/assistant rows (oldest first),
    # excluding the row we just saved, then the current user message last.
    # A covert account starts clean: no shared conversation thread is spliced,
    # only its own archive (recall) remains reachable.
    history = covert_mode? ? [] : BentoHistory.call(excluding_id: user_message.id)

      # Volatile: the clock/status line, plus the one world fact that changes within
      # a conversation (the time of day). Both used to sit at the END of the system
      # block, which is precisely where they broke llama.cpp prefix caching and
      # pushed the entire message history outside the reusable prefix. Injected as
      # trailing content on the final user message by LmStudio::RequestBuilder.
      # See lib/lm_studio/request_builder.rb.
      #
      # The RUNTIME_SEPARATOR banner travels with it: the model still needs to be
      # told what the line is, and dropping the label would be a silent prompt
      # regression.
      # RECALL TRAVELS HERE, NOT IN THE SYSTEM BLOCK.
      #
      # The recall digest is the one block that changes on every single turn,
      # because it now samples the newest messages. Left inside the system block
      # it invalidates llama.cpp's prompt prefix every turn, and the entire
      # conversation history falls outside the reusable prefix. Measured on the
      # engine: 4,523 tokens (97.5%) reused while recall sat frozen, and 0
      # reused on the turn after a correct recall changes it.
      #
      # It belongs with the clock and the status line: volatile, per-request,
      # appended to the final user message. It keeps its own separator so she
      # still knows which block she is reading.
      recall = testing_profile? ? nil : BentoRecall.call
      recall_block = recall.present? ? "#{BentoSystemBlock::RECALL_SEPARATOR}#{recall}" : nil
      archived_recall = testing_profile? ? nil : BentoLongTermMemory.relevant_summary(text)
      archived_recall_block = if archived_recall.present?
                                "#{BentoSystemBlock::ARCHIVED_RECALL_SEPARATOR}#{archived_recall}"
      end
      # The covert builder takes the SAME digest under the name `recall:`, but
      # renders it as the ARCHIVE. That is deliberate: covert mode is a separate
      # thread and the archive is how the past stays reachable. Dropping the
      # kwarg did not relocate the archive, it deleted it -- caught by the
      # existing "archive still reachable" example.
      archive = recall

      # A pending one-shot notice rides here too -- at the END, where she reads
      # what is current. It is removed by BentoNotice once she has actually
      # replied, not when it is rendered, so a 502 cannot silently eat it.
      notice = BentoNotice.pending? ? "===== AVISO =====\n#{BentoNotice.peek}" : nil

      # What is playing, if anything. Same shape as the clock and the notice: a
      # per-request fact at the END, outside the cached prefix, because music she
      # does not know about is music she cannot react to.
      #
      # Gated on the house for the same reason BentoStatus withholds its probe
      # chain from a stranger: one mpv daemon serves every tenant on the box, so
      # what is playing is host state, not tenant state. Telling a stranger what
      # is playing in the owner's house is a cross-tenant leak, and the music
      # tools themselves are already refused to a non-owner by authorize_music!.
      music_line = music_status_line

      status_line = [ BentoSystemBlock::RUNTIME_SEPARATOR + BentoStatus.line,
                     BentoWorld.clock,
                     recall_block,
                     archived_recall_block,
                     notice,
                     music_line ].compact.join("\n").presence

    if testing_profile?
      system_block = BentoTestingSystem.build
    else
      long_term = BentoLongTermMemory.recent_summary if covert_mode? && Current.business_id
      system_block = if covert_mode?
                       BentoCoderSystem.build(recall: archive, long_term: long_term)
      else
                       BentoSystemBlock.build(memory_mode: BentoMemoryMode.current)
      end

      system_block += "\n\n#{BentoCoderDirective.content}" if covert_mode?
      system_block += "\n\n#{files_context}"
      system_block += BentoWorld.block(mode: normalized_chat_mode)
    end


    # SYSTEM-BLOCK STABILITY INSTRUMENTATION.
    #
    # The cacheable-prefix fix moved the clock out of the cached block, which
    # turned a GUARANTEED break every turn into a CONDITIONAL one. Big Pickle
    # is right that the condition is unmeasured: the block still contains
    # BentoSelfNotes.read_all (which BENTO HERSELF writes via @belief /
    # @self_save), files_context (a digest of the on-disk file set), and
    # BentoWorld.block. Any belief she records, any file created or removed,
    # and the prefix is invalidated -- with nothing anywhere saying so.
    #
    # So: hash the system block on every request and log whether it matches the
    # previous one. Turns the cache from "measured once, under ideal
    # conditions" into something visible per turn. If the hit rate collapses in
    # real use, the fix is wrong in practice and this is what will have shown
    # it -- not a 40-second reply someone eventually blames on "the cache".
    #
    # Only the digest is logged. Never the block itself: it carries her soul,
    # her memory, and the tenant's conversation.
    log_system_block_stability(system_block)

    payload = LmStudio::RequestBuilder.build(
      {
        model: image ? ENV.fetch("BENTO_ENGINE_MODEL", LmStudio::DEFAULT_MODEL) : (params[:model].presence || "bento-mvp"),
        messages: history + [ { "role" => "user", "content" => engine_input(image, text) } ],
        max_tokens: max_tokens_param,
        temperature: params[:temperature]
      },
      system_block: system_block,
      trailing_system: status_line
    )

    # Generation runs asynchronously so the browser socket can never die under
    # a long model call (and a busy 27B 502 can be retried by the worker).
    # The user row stays `queued` and the frontend reconciles /messages after
    # the 202 the same way it would after a slow synchronous reply.
    BentoPromptJob.perform_later(Current.business_id, user_message.id,
                                 "chat_mode" => Current.chat_mode, "payload" => payload)

    render json: { "id" => user_message.id, "status" => user_message.generation_status },
           status: :accepted
  rescue ActiveRecord::RecordInvalid => e
    render json: { "error" => { "message" => e.record&.errors&.full_messages&.to_sentence.presence || "invalid record" } },
           status: :unprocessable_entity
  rescue ActiveStorage::FileNotFoundError, ActiveStorage::IntegrityError
    render json: { "error" => { "message" => "imagem indisponível no disco" } }, status: :not_found
  end

    # A speech engine returns TEXT. It does not return "something a person
    # said" -- it returns what it inferred, and on bad input it invents fluent,
    # confident prose. That is not a Whisper quirk, it is what an STT model does
    # when handed audio with no speech in it: music, a fan, a road, a chair
    # being scraped. It is optimised to produce language, so silence becomes
    # language, and it does so without lowering its voice.
    #
    # This matters more than it looks, because of what the caller does next.
    # Whatever we return here is inserted into the conversation as a message
    # from the USER. A hallucinated sentence is not a cosmetic error in that
    # position: it is something Bento will read as "Pedro said this", reason
    # about, and act on, and there is no marker anywhere in her context
    # distinguishing it from something he actually typed.
    #
    # So the response is deliberately NOT just the text. It carries:
    #   * unverified:true    -- no confidence was checked, because whisper.cpp's
    #                           /inference does not return one we can trust;
    #   * source:"microphone" -- WHICH capture produced this, so a caller can
    #                           refuse a non-voice source outright;
    #   * the raw text, unchanged, never silently cleaned.
    #
    # The client is expected to surface that unverified flag to the human and
    # must not auto-send on its own. The reason this is a comment and not a
    # hard rejection: rejecting every low-confidence transcript would make the
    # microphone unusable in a noisy room, and the decision about whether SHE
    # heard him belongs to Pedro, in front of her, not to a threshold chosen
    # by whoever wrote this file. The contract is to tell the truth about what
    # we know rather than to launder a guess into a first-person message.
    #
    # This is also the standing objection to routing music through the
    # microphone. If a track ever reaches this endpoint, whatever comes back is
    # an invention wearing the punctuation of a lyric, and it would enter her
    # conversation attributed to him. Music belongs on a data path (title,
    # artist, texture), never on the voice path. -- and it outlives whatever we
    # decide about the music question tonight.
    def transcribe
      authorize :bento_chat, :transcribe?
      return render(json: { "error" => { "message" => "STT disabled" } }, status: :not_found) unless SpeechToText::Registry.enabled?
      return render(json: { "error" => { "message" => "audio content type required" } }, status: :unsupported_media_type) unless audio_content_type?
      return render(json: { "error" => { "message" => "audio too large" } }, status: :payload_too_large) if request.content_length.to_i > TRANSCRIPTION_LIMIT_BYTES

      audio = request.body.read(TRANSCRIPTION_LIMIT_BYTES + 1).to_s
      return render(json: { "error" => { "message" => "audio too large" } }, status: :payload_too_large) if audio.bytesize > TRANSCRIPTION_LIMIT_BYTES
      return render(json: { "error" => { "message" => "empty audio" } }, status: :bad_request) if audio.empty?

      reply = SpeechToText::Registry.adapter_for(:whisper).transcribe(audio, content_type: request.media_type)
      unless reply.success?
        return render(json: { "error" => { "message" => "STT upstream error" } }, status: :bad_gateway)
      end

      text = reply.body.is_a?(Hash) ? reply.body["text"].to_s : reply.body.to_s
      return render(json: { "error" => { "message" => "STT returned empty text" } }, status: :bad_gateway) if text.blank?

      render json: { "text" => text, "unverified" => true, "source" => "microphone" }
    end

  def look
    authorize :bento_chat, :look?
    return render(json: { "error" => { "message" => "look requests must be JSON" } }, status: :unsupported_media_type) unless json_request?
    return render(json: { "error" => { "message" => "unsupported look event" } }, status: :unprocessable_entity) unless params[:event].to_s == "look_requested"

    interval = params[:interval_seconds].blank? ? LOOK_DEFAULT_INTERVAL_SECONDS : Integer(params[:interval_seconds], exception: false)
    unless interval && interval.between?(LOOK_MIN_INTERVAL_SECONDS, 3600)
      return render(json: { "error" => { "message" => "look interval must be between 30 and 3600 seconds" } }, status: :unprocessable_entity)
    end

    render json: {
      "event" => "look_requested",
      "request_id" => SecureRandom.uuid,
      "consent_required" => true,
      "interval_seconds" => interval
    }
  end

  # of the browser's installed TTS voices (several Linux builds expose none).
  def speech
    authorize :bento_chat, :speech?

    text = params[:text].to_s[0, 2000].strip
    return head(:no_content) if text.blank?

    wav = BentoTts.synthesize(text, voice: BentoTts.voice_for(current_user&.email))
    return head(:service_unavailable) if wav.nil?

    send_data wav, type: "audio/wav", disposition: "inline"
  end

  # File-sharing tool for the console: list (or search, via `/share *termo*`)
  # what was shared with Bento. Search matches the shared name and the note;
  # a blank/absent term falls back to the full newest-first list.
  def files
    authorize :bento_chat, :files?

    relation = params[:q].to_s.strip.presence ? BentoFile.by_term(params[:q]) : BentoFile.all
    rows = relation.reorder(created_at: :desc, id: :desc)
                   .limit(50)
                   .to_a

    render json: rows.map do |file|
      {
        id: file.id, name: file.name, note: file.note,
        content_type: file.content_type, byte_size: file.byte_size
      }
    end
  end

  # Accept a shared file (multipart). Tenancy is handled by the middleware; the
  # row lands in the current business via the RLS trigger.
  def upload
    authorize :bento_chat, :upload?

    uploaded = params[:file]
    return head(:bad_request) if uploaded.blank?

    if uploaded.respond_to?(:size) && uploaded.size > BentoFile::LIMIT_BYTES
      return head(:payload_too_large)
    end

    content_type = uploaded.content_type if uploaded.respond_to?(:content_type)
    unless BentoFile.accepted_content_type?(content_type)
      return render(json: { "error" => { "message" => "tipo de arquivo não aceito" } },
                    status: :unsupported_media_type)
    end

    file = BentoFile.create_with_upload!(
      business: Current.business,
      uploaded: uploaded,
      name: params[:name],
      note: params[:note],
      user: current_user
    )

    render json: { id: file.id, name: file.name, byte_size: file.byte_size }
  rescue ActiveRecord::RecordInvalid => e
    render json: { "error" => { "message" => e.record&.errors&.full_messages&.to_sentence.presence || "arquivo inválido" } },
           status: :unprocessable_entity
  end

  def download
    authorize :bento_chat, :download?

    file = BentoFile.find(params[:id])
    attachment = file.blob
    return head(:not_found) unless attachment&.attached?

    blob = attachment.blob
    response.headers["Content-Disposition"] = ActionDispatch::Http::ContentDisposition.format(
      disposition: "attachment",
      filename: file.name
    )
    response.headers["Content-Type"] = blob.content_type.presence || "application/octet-stream"
    self.response_body = blob_stream(blob)
  end

  # Memory-mode toggle surface for the console (/memoria command). The mode is
  # a config-level file shared by every tenant, exactly like the soul/memory
  # blocks. Served with the session-cookie CSRF gate (console-only command).
  def memory_mode
    authorize :bento_chat, :memory_mode?

    render json: { mode: BentoMemoryMode.current }
  end

  def set_memory_mode
    authorize :bento_chat, :memory_mode?

    mode = params[:mode].to_s
    unless BentoMemoryMode::MODES.include?(mode)
      return render(json: { "error" => { "message" => "modo inválido: use static, living ou hybrid" } },
                    status: :unprocessable_entity)
    end

    BentoMemoryMode.set!(mode)
    render json: { mode: BentoMemoryMode.current }
  rescue SystemCallError
    render json: { "error" => { "message" => "impossível gravar o modo — verifique permissões do arquivo" } },
           status: :service_unavailable
  end

  private

    # What is playing, if anything, as a trailing-block line -- or nil.
    #
    # BentoProfile.bento? is the predicate BentoStatus#own_house? and
    # BentoWorld#own_house? both delegate to. Identity, not permission: a writable
    # stranger is still a stranger, and one mpv daemon serves every tenant here, so
    # the answer is host state and a stranger must not receive it.
    def music_status_line
      return nil unless BentoProfile.bento?(Current.business_id)

      track = BentoTool::MusicPlayer.new.now_playing
      # now_playing answers "" for a running player whose path is absent
      # (File.basename(nil.to_s, ".*")), so blank means "nothing to report" rather
      # than an empty music line sitting in her context forever.
      "===== MÚSICA =====\ntocando agora: #{track}" if track.present?
    rescue StandardError
      # This is on the request path, where MusicPlayer::TIMEOUT is 4s and #health is
      # an uncached round trip, so an absent daemon can cost real time. It must never
      # cost her the turn, nor the clock, notice and recall beside this line.
      nil
    end

  # Resolve the optional image_id into a tenant-scoped image BentoFile within
  # the vision size cap. Renders the error response (404/413) and returns nil
  # when anything is off; create() aborts via performed?.
  def resolve_uploaded_image
    return nil if params[:image_id].blank?

    file = BentoFile.find_by(id: params[:image_id])
    unless file&.image?
      render json: { "error" => { "message" => "imagem não encontrada" } }, status: :not_found
      return nil
    end
    unless file.blob.attached?
      render json: { "error" => { "message" => "imagem indisponível" } }, status: :not_found
      return nil
    end
    if [ file.byte_size.to_i, file.blob.blob.byte_size.to_i ].max > BentoFile::VISION_MAX_BYTES
      render json: { "error" => { "message" => "imagem grande demais (máx. 2MB)" } }, status: :payload_too_large
      return nil
    end
    file
  end

  # `max_tokens` is client-supplied, and the engine is a *reasoning* model: it
  # spends budget on `reasoning_content` before emitting any visible `content`.
  # A small budget therefore returns a perfectly successful response whose
  # `content` is empty — which reaches the console as "Bento went quiet". So the
  # value is coerced and clamped here instead of being passed through raw.
  #
  # Raised 2026-09-30, with the reasoning-vs-memory mix measured rather than
  # assumed. 48k is the *card*; `max_tokens` is an output budget, so the two do
  # not compete — the binding constraint is how much she thinks before she
  # speaks, and the data says both extremes are real: 127 of 959 stored answers
  # carry >4000 chars of `reasoning_content`, and the longest reply ever stored is
  # 27_597 chars. 24_000 as a *ceiling* was cutting real answers.
  #
  # 8k is a floor, not a wish. Measured: at `max_tokens` 2000 this model spent
  # the whole allowance on reasoning and returned `content: ""` after 110s — a
  # successful response with nothing in it. The floor now sits above that failure
  # so a stale client asking for the old number is lifted to a safe value rather
  # than passed through, and the default is a ceiling she almost never reaches:
  # `max_tokens` is a ceiling, not a cost, and at a p50 of 281 tokens she still
  # writes 281 under a 24k budget because the engine stops on its own.
  MIN_MAX_TOKENS = 8_192
  # The live engine's loaded context, read from LM Studio itself:
  #   GET http://127.0.0.1:1234/api/v0/models
  #   "max_context_length": 262144, "loaded_context_length": 72192
  # 72_192 is what is actually loaded and therefore the number budgets must be
  # sized against. The 262_144 is the model's advertised upper bound and is NOT
  # what is running. Was 80_000, which was never measured against either.
  CONTEXT_CARD_TOKENS = 72_192
  # The buffer reserved for the engine finishing its own bookkeeping. Documented
  # rather than enforced: nothing reads CONTEXT_BUDGET_TOKENS, so these three
  # constants are documentation that reads like code. The numbers below were
  # sized against the measured worst-case prompt instead, which is why they are
  # safe even though these constants cannot enforce it.
  CONTEXT_MARGIN_TOKENS = 8_000
  CONTEXT_BUDGET_TOKENS = CONTEXT_CARD_TOKENS - CONTEXT_MARGIN_TOKENS

  # Measured worst-case prompt is 14_080 tokens (system 546 + recall 1_664 + a
  # FULL 24_000-byte belief file 5_942 + 45 rendered history messages 5_868 +
  # ~60 framing), so every cap here is checked against 72_192 - 14_080 = 58_112
  # rather than against the old ~5_700 prompt estimate, which was optimistic by
  # roughly 2_400 tokens at 20 messages of history.
  #
  # MAX_MAX_TOKENS was 55_000. With 45 messages of history that put prompt +
  # completion at 69_080, which still fits the card but leaves only 3_112 tokens
  # of margin, and it left no room for MAX_RETRY_MAX_TOKENS to stay above it by
  # RETRY_HEADROOM (see BentoPromptJob::MAX_RETRY_MAX_TOKENS). 50_000 restores
  # an 8_112-token margin at worst case and keeps the retry a real step up.
  MAX_MAX_TOKENS = 50_000
  # `max_tokens` is a ceiling, not a cost: the engine stops on its own, and at a
  # p50 of 281 tokens she writes 281 regardless. DEFAULT_MAX_TOKENS is therefore
  # a ceiling she almost never reaches, not a quota.
  DEFAULT_MAX_TOKENS = 50_000

  def max_tokens_param
    raw = params[:max_tokens]
    return DEFAULT_MAX_TOKENS if raw.blank?

    value = Integer(raw.to_s.strip, exception: false)
    return DEFAULT_MAX_TOKENS if value.nil?

    value.clamp(MIN_MAX_TOKENS, MAX_MAX_TOKENS)
  end

  # Content handed to the engine: plain text, or a multimodal array carrying
  # the base64 image (blobs are capped at 2MB, so this stays in memory).
  def engine_input(image, text)
    return text unless image

    bytes = Base64.strict_encode64(image.blob.open { |file| file.read })
    [
      { type: "text", text: text },
      { type: "image_url", image_url: { url: "data:#{image.content_type};base64,#{bytes}" } }
    ]
  end

  def blob_stream(blob)
    Enumerator.new do |chunks|
      blob.service.open(blob.key, checksum: blob.checksum) do |file|
        while (chunk = file.read(DOWNLOAD_CHUNK_BYTES))
          chunks << chunk
        end
      end
    end
  end

  # Digest-of-digest, per the pattern BentoStatus already uses for its probe
  # cache. Short, stable across processes, and it never reveals content.
  def log_system_block_stability(system_block)
    digest = Digest::SHA256.hexdigest(system_block.to_s)[0, 16]
    previous = self.class.last_system_block_digest
    changed = previous.present? && previous != digest
    self.class.last_system_block_digest = digest
    if previous.blank?
      Rails.logger.info("bento_prefix: system block established digest=#{digest} chars=#{system_block.to_s.bytesize}")
    elsif changed
      Rails.logger.warn("bento_prefix: system block CHANGED digest=#{digest} chars=#{system_block.to_s.bytesize} (previous #{previous}) -- cache will miss this turn")
    end
  end

  def self.last_system_block_digest
    @last_system_block_digest
  end

  def self.last_system_block_digest=(value)
    @last_system_block_digest = value
  end

  def files_context
    template = Rails.root.join("config/bento/files-tool.txt").read(encoding: "UTF-8")
    template.gsub("<lista>", BentoFilesDigest.call)
  end

  def json_request?
    request.media_type == "application/json"
  end

  def audio_content_type?
    request.media_type.to_s.start_with?("audio/")
  end

  def normalized_chat_mode
    mode = params[:mode].to_s.strip.downcase
    CHAT_MODES.include?(mode) ? mode : DEFAULT_CHAT_MODE
  end

  def render_unsupported_media_type
    render json: { "error" => { "message" => "content-type must be application/json" } },
           status: :unsupported_media_type
  end

  def current_theme
    Current.business.settings.dig("bento", "ui", "theme").presence || "matrix"
  end

  def speech_enabled?
    Current.business.settings.dig("bento", "ui", "speech") != false
  end

  def covert_mode?
    current_user.covert_mode?
  end

  def testing_profile?
    current_user.email.to_s.split("@").first.to_s.casecmp?("testing")
  end


  # Derive the terminal's identity from the signed-in user and their business
  # (pedro@bento for the seeded Bento Local), with sensible plain fallbacks.
  def console_hostname
    user = current_user.email.to_s.split("@").first.to_s.downcase
                       .tr("^a-z0-9", "").presence || "user"
    host = Current.business.name.to_s.split.first.to_s.downcase
                  .tr("^a-z0-9", "").presence || "bento"
    "#{user}@#{host}"
  end

  def console_session
    "session/#{current_user.id.to_s.last(4)}"
  end

  def user_text
    Array(params[:messages]).reverse.find { |m| m["role"] == "user" && m["content"].present? }&.dig("content")
  end
end
