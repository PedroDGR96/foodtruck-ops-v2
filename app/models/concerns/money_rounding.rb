# The single rounding point for every monetary value in the app.
#
# Scale and mode are defined exactly once, here. `OrderPayment` (Payment#amount,
# the choke point every payment write funnels through) and `DailyReport`
# aggregates both quantize through this module, so the value stored on a row and
# the value a report sums out of SQL can never disagree on scale or rounding.
#
# Why BigDecimal and not Float arithmetic: the decimal literals that actually
# reach us as Floats (2.675, 0.03 / 2, 0.1 + 0.2) are not exactly representable
# in binary, so error is already baked in before rounding is applied. Converting
# through `to_s` rounds the number the user typed, instead of its nearest double.
module MoneyRounding
  # Money is persisted as numeric(12,2): cents are the smallest unit.
  SCALE = 2

  # Half-up, deliberately NOT banker's rounding (ROUND_HALF_EVEN). A half-cent
  # must always round away from zero. Banker's rounding would send 0.025 down to
  # 0.02 and 0.035 up to 0.04 for the same input shape, which is not how an
  # invoice total or a cash drawer is allowed to behave.
  MODE = BigDecimal::ROUND_HALF_UP

  # Quantizes any representation we can be handed (String from params, Float
  # from a calculator, BigDecimal from the database, Integer) to SCALE decimals
  # using MODE.
  #
  # nil returns nil so `validates :amount, numericality:` still reports
  # "is not a number" rather than the writer raising. Non-numeric input is
  # passed through untouched for the same reason: the record must stay invalid,
  # not crash the request.
  def self.round(value)
    return nil if value.nil?

    BigDecimal(value.to_s).round(SCALE, MODE)
  rescue ArgumentError, TypeError
    value
  end
end
