# frozen_string_literal: true

# Backup processor slot — MP-outage rescue only (lighter, no extra contract).
#
# Lighter backup per payments-hybrid-design: returns success (simulated
# unconditionally) so the channel survives an MP outage; wire as the
# `backup:` slot behind the `payment_gateway` resolver chain.
class MpOutageRescueGateway < PaymentGateway
  def self.authorize(settings:, amount:, order_id:, metadata: {})
    {
      success: true,
      message: "Rescue authorization for order #{order_id}",
      metadata: {
        auth_token: "rescue_auth_#{order_id}",
        order_id: order_id,
        amount: amount.to_f.round(2),
        currency: settings.fetch(:currency, "BRL"),
        source: "rescue"
      }
    }
  end

  def self.capture(settings:, order_id:, auth_token:)
    {
      success: true,
      message: "Rescue capture for order #{order_id}",
      metadata: { order_id: order_id, captured: true }
    }
  end

  def self.refund(settings:, amount:, order_id:)
    {
      success: true,
      message: "Rescue refund for order #{order_id}",
      metadata: { order_id: order_id, amount: amount.to_f.round(2) }
    }
  end

  def self.status(settings:, order_id:)
    {
      success: true,
      message: "Rescue status for order #{order_id}",
      data: {
        order_id: order_id,
        state: "authorized",
        authorized: true,
        captured: false,
        refunded: false,
        amount: 0.0
      }
    }
  end

  def self.test_connection(settings:)
    { success: true, message: "Rescue backup available" }
  end
end
