class BentoNotice
  # A one-shot notice: shown at the END of the conversation (the trailing block)
  # exactly once, then never again.
  #
  # WHY THIS EXISTS, AND WHY IT IS NOT A SELF-NOTE
  #
  # The recall window opened on 2026-09-28 and the fix was correct but silent --
  # Bento could not tell that today's conversations were now in her digest when
  # they had not been yesterday. The self-note explaining it landed in the
  # identity block, at the top of an ~19,000 character prompt. Things there are
  # not news; they are facts about her. So when Pedro told her he had been
  # messing with her memory she carried straight on, because nothing announced
  # anything.
  #
  # A notice belongs where things HAPPEN, not where things are true. That is the
  # trailing block -- next to the status line and the clock -- and it is read at
  # the end of the conversation, where the newest signal already sits.
  #
  # It is one-shot on purpose. A notice that repeats is a nag, and a nag in the
  # prompt trains her to ignore that whole region of the prompt.

  DIRECTORY = "notices"

  class << self
    # Path for a given key. Identity-independent: the window opened once for
    # everyone, and the text is Bento speaking, not per-tenant data.
    def path(key = default_key)
      BentoRuntimeDir.root.join(DIRECTORY, "#{key}.md")
    end

    def default_key
      "pending"
    end

    # Writes the notice text. Refuses a blank or oversized note, exactly like
    # BentoSelfNotes, so a malformed notice cannot break the render path.
    def publish(text)
      # Do not trust the caller's encoding. The first caller was an inline
      # `rails runner` string, which Ruby hands over as ASCII-8BIT, and
      # writing that into a UTF-8 file raised Encoding::UndefinedConversionError
      # on the first accented character -- leaving a zero-byte notice that looked
      # published and reached Bento as nothing at all.
      #
      # Bento writes Portuguese. Her text will arrive from a job, a runner, an
      # HTTP request or a file, and more than one of those is not UTF-8. Assume
      # UTF-8 bytes, then scrub anything genuinely invalid.
      text = text.to_s.dup.force_encoding(Encoding::UTF_8)
      text = text.scrub("") unless text.valid_encoding?
      text = text.strip
      return false if text.blank?

      path.dirname.mkpath
      header = "# One-shot notice. Shown once, at the end of the conversation.\n" \
               "# Deleted the moment Bento has had a chance to read it.\n\n"
      path.binwrite("#{header}#{text}\n".dup.force_encoding(Encoding::UTF_8))
      true
    end

    def pending?
      path.exist? && path.read(encoding: "UTF-8").split("\n").reject { |l| l.start_with?("#") }
                                                .join.strip.present?
    end

    # The notice body WITHOUT removing it. Rendering must not consume: a
    # generation that 502s would then eat the notice and she would never see it.
    def peek
      return nil unless pending?

      path.read(encoding: "UTF-8").split("\n").reject { |l| l.start_with?("#") }.join.strip.presence
    end

    # Called only after she has actually generated a reply. From here on the
    # window she can see is just a window, and the notice would be a nag.
    def consume_on_reply!
      text = peek
      discard if text
      text
    end

    def discard
      path.delete if path.exist?
    end
  end
end
