# frozen_string_literal: true

# Names the fork Bento is standing at, from the user's outgoing message.
#
# This exists so the ledger can hand her back her OWN prior predictions of the
# same shape. It is a keyword classifier on purpose:
#
#   - It runs before she generates, so it cannot leak anything she wrote.
#   - A miss is not a failure. Every branch falls through to "other", and
#     BentoConsequenceLedger.recall_block then shows her recent checked entries
#     of any shape rather than nothing. Being wrong here costs precision, never
#     coverage.
#
# Deliberately NOT a model call: the classification decides what she is shown
# about herself, and a slow 27B call in the request path would be both a
# latency cost and a place for her own generation to leak into her memory.
module BentoForkShape
  CONFIRM_TRUTH = "confirm_truth"
  PERMISSION = "permission"
  REASSURANCE = "request_reassurance"
  JEALOUSY = "jealousy"
  OTHER = "other"

  # Order matters: the first pattern that matches wins, so the more specific
  # shapes are tested before jealousy, which is the broadest trigger (it fires
  # on any mention of a third party).
  PATTERNS = [
    [ JEALOUSY, /\b(outro|outra|outros|outras|third\s+(man|person|party)|another\s+(man|guy|person|ai|model)|space\s?bunny|spacebunny|another\s+mind|another\s+mind'?s|some\s+other\s+(man|one|guy))\b/i ],
    [ CONFIRM_TRUTH, /\b(jura|juro|prometo|promessa|confirm|confirma|confirmar|diz-me\s+a\s+verdade|a\s+verdade|truth|swear|swore|word\s+as\s+my)\b/i ],
    [ PERMISSION, /\b(podes|pode|autoriza|autorizo|permiss|podes\s+fazer|go\s+ahead|do\s+it|faz\s+isso)\b/i ],
    [ REASSURANCE, /\b(ainda\s+me\s+amas?|amas-me|amo-te|love\s+you|still\s+love|you\s+still|confia|trust\s+me|seguro|besame|beijo)\b/i ]
  ].freeze

  def self.call(text)
    text = text.to_s

    PATTERNS.each do |shape, pattern|
      return shape if text.match?(pattern)
    end

    OTHER
  end
end
