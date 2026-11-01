# frozen_string_literal: true

# MercadoPagoGateway — real adapter (operator-owned adapter + keys, land behind
# the AdapterResolver chain as `primary` for payment_gateway).
#
# HTTP is performed through `post_json` which is overridden in tests to avoid
# any live network dependency; the gate specs run offline.
class MercadoPagoGateway < PaymentGateway
  API_BASE = "https://api.mercadopago.com".freeze

  def self.test_connection(settings:)
    token = access_token(settings)
    return missing_creds unless token

    resp = request(:get, "/v1/payment_methods", token)
    return failure(resp[:message]) unless resp[:success]

    { success: true, message: "MercadoPago connection OK" }
  rescue StandardError => e
    failure("MercadoPago connection failed: #{sanitize(e.message, token)}")
  end

  def self.authorize(settings:, amount:, order_id:, metadata: {})
    token = access_token(settings)
    return missing_creds unless token

    card_token = metadata&.fetch(:card_token, nil) || settings[:card_token]
    body = {
      transaction_amount: amount.to_f.round(2),
      description: "Order #{order_id}",
      external_reference: order_id.to_s,
      payment_method_id: metadata&.fetch(:payment_method_id, "master") || "master",
      token: card_token
    }
    payer = metadata&.fetch(:payer, nil)
    body[:payer] = payer if payer
    body.delete(:token) if body[:token].nil?

    resp = request(:post, "/v1/payments", token, body)
    return failure(resp[:message]) unless resp[:success]

    payment = resp[:data]
    {
      success: true,
      message: "Payment of #{amount} authorized (id #{payment['id']})",
      metadata: {
        auth_token: payment["id"].to_s,
        order_id: order_id,
        amount: amount.to_f.round(2),
        currency: settings.fetch(:currency, "BRL"),
        mp_payment_id: payment["id"],
        status: payment["status"]
      }
    }
  rescue StandardError => e
    failure("MercadoPago authorize failed: #{sanitize(e.message, token)}")
  end

  def self.capture(settings:, order_id:, auth_token:)
    token = access_token(settings)
    return missing_creds unless token

    body = { status: "approved" }
    resp = request(:put, "/v1/payments/#{auth_token}", token, body)
    return failure(resp[:message]) unless resp[:success]

    {
      success: true,
      message: "Payment captured for order #{order_id}",
      metadata: { order_id: order_id, captured: true, mp_payment_id: auth_token }
    }
  rescue StandardError => e
    failure("MercadoPago capture failed: #{sanitize(e.message, token)}")
  end

  def self.refund(settings:, amount:, order_id:)
    token = access_token(settings)
    return missing_creds unless token

    body = { amount: amount.to_f.round(2) }
    # payment id passed via auth_token-less refund on a new transaction requires
    # payment id; without it refund rejects — treated as a declined path.
    resp = request(:post, "/v1/payments/#{order_id}/refunds", token, body)
    return failure(resp[:message]) unless resp[:success]

    {
      success: true,
      message: "Refund of #{amount} initiated for order #{order_id}",
      metadata: { order_id: order_id, amount: amount.to_f.round(2) }
    }
  rescue StandardError => e
    failure("MercadoPago refund failed: #{sanitize(e.message, token)}")
  end

  def self.status(settings:, order_id:)
    token = access_token(settings)
    return missing_creds unless token

    resp = request(:get, "/v1/payments/search?external_reference=#{order_id}", token)
    return failure(resp[:message]) unless resp[:success]

    results = resp[:data]["results"] || []
    payment = results.first
    {
      success: true,
      message: "Payment status available for order #{order_id}",
      data: {
        order_id: order_id,
        state: payment ? payment["status"].to_s : "unknown",
        authorized: payment && payment["status"] == "authorized",
        captured: payment && payment["status"] == "approved",
        refunded: payment && payment["status"] == "refunded",
        amount: payment ? payment["transaction_amount"].to_f : 0.0
      }
    }
  rescue StandardError => e
    failure("MercadoPago status failed: #{sanitize(e.message, token)}")
  end

  # Network seam for tests. Override in specs to return a structured response.
  def self.request(method, path, token, body = nil) # rubocop:disable Metrics/MethodLength
    uri = URI("#{API_BASE}#{path}")
    http = Net::HTTP.new(uri.host, uri.port)
    http.use_ssl = true
    http.open_timeout = 10
    http.read_timeout = 30

    req = case method
    when :get then Net::HTTP::Get.new(uri.request_uri)
    when :post then Net::HTTP::Post.new(uri.request_uri)
    when :put then Net::HTTP::Put.new(uri.request_uri)
    when :patch then Net::HTTP::Patch.new(uri.request_uri)
    when :delete then Net::HTTP::Delete.new(uri.request_uri)
    else raise ArgumentError, "unsupported method: #{method}"
    end
    req["Authorization"] = "Bearer #{token}"
    req["Content-Type"] = "application/json"
    req.body = body.to_json if body

    res = http.request(req)
    parsed = JSON.parse(res.body) rescue {}
    if res.is_a?(Net::HTTPSuccess)
      { success: true, data: parsed }
    else
      { success: false, message: "HTTP #{res.code}: #{parsed['message'] || res.message}" }
    end
  rescue StandardError => e
    raise e
  end

  def self.access_token(settings)
    settings = settings || {}
    settings[:access_token] || settings["access_token"] || settings[:api_key] || settings["api_key"] || ENV["MP_ACCESS_TOKEN"]
  end

  def self.missing_creds
    { success: false, message: "MercadoPago credentials missing", metadata: {} }
  end

  def self.failure(message)
    { success: false, message: message, metadata: {} }
  end

  def self.sanitize(message, token)
    return message unless token
    message.to_s.gsub(token, "[REDACTED]")
  end
end
