# frozen_string_literal: true

# The shared conformance contract for the adapter seam (T13-A).
#
# Every adapter in `Adapters::ADAPTERS` must answer every operation in its
# documented contract with the same result shape:
#
#   * a Hash with symbol keys (an Array of such Hashes for a bulk operation);
#   * `:success` present and exactly true or false;
#   * `:message` present and a non-empty String;
#   * no key outside the documented vocabulary (`:success`, `:message`,
#     `:metadata`, `:data`, `:cost`);
#   * any documented payload key present with its documented type — `:metadata`
#     and `:data` a Hash with symbol keys, `:cost` a Numeric.
#
# The seam exists so a real provider can land later without rewriting specs. A
# real adapter that returns `{"success" => true}`, omits `:message`, or nests a
# string-keyed payload fails here, loudly. That failure is the point: the
# redesign found this seam to be "a contract with no conformance test", and a
# gate that cannot fail is worse than no gate.
#
# Sample arguments and required keys live in `AdapterConformance::CASES`, one
# entry per registry key. Keys listed are the *minimum* documented shape.
#
# A note on negatives: the mocks use TWO idioms for bad input — a `success:false`
# result (payment capture with a stale token, messaging's unknown bulk type) and
# an `ArgumentError` (messaging/ maps validate their inputs). `CASES[:negative]`
# records which idiom an adapter actually documents; adapters with neither (a
# bare `KeyError` on missing args is not a documented contract) omit it. That
# inconsistency is real and is surfaced here rather than papered over.
module AdapterConformance
  # The complete top-level vocabulary a conforming result may use. A key
  # outside this set is an undocumented shape and fails the harness.
  ALLOWED_KEYS = %i[success message metadata data cost].freeze

  CASES = {
    "payment_gateway" => {
      operations: [
        { name: "authorize", args: { settings: { currency: "BRL" }, amount: 12.34, order_id: "order-1",
                                     metadata: { source: "spec" } },
          payload: :metadata, payload_keys: %i[auth_token order_id amount currency] },
        { name: "capture", args: { settings: {}, order_id: "order-1", auth_token: "mock_auth_order-1" },
          payload: :metadata, payload_keys: %i[order_id captured] },
        { name: "refund", args: { settings: {}, amount: 12.34, order_id: "order-1" },
          payload: :metadata, payload_keys: %i[order_id amount] },
        { name: "status", args: { settings: {}, order_id: "order-1" },
          payload: :data, payload_keys: %i[order_id state] }
      ],
      negative: { mode: :result, name: "capture",
                  args: { settings: {}, order_id: "order-1", auth_token: "not-the-token" } }
    },
    "messaging" => {
      operations: [
        { name: "send_whatsapp", args: { settings: {}, phone: "5511999999999", message: "olá" } },
        { name: "send_sms", args: { settings: {}, phone: "5511999999999", message: "olá" }, payload: :cost },
        { name: "send_email", args: { settings: {}, email: "cliente@example.com", message: "olá" } },
        { name: "bulk_send",
          args: { settings: {}, messages: [ { type: "sms", to: "5511999999999", body: "olá" } ] },
          collection: true, payload: :cost }
      ],
      negative: { mode: :result, collection: true, name: "bulk_send",
                  args: { settings: {}, messages: [ { type: "carrier_pigeon", to: "x", body: "y" } ] } }
    },
    "fiscal" => {
      operations: [
        { name: "emit_nfc_e", args: { settings: {}, args: { order_id: "order-1", payment_method: "pix",
                                                            total_amount: 12.34 } },
          payload: :data, payload_keys: %i[order_id nfc_e_number status] },
        { name: "emit_nf_e", args: { settings: {}, args: { order_id: "order-1", payment_method: "card",
                                                           total_amount: 12.34 } },
          payload: :data, payload_keys: %i[order_id nf_e_number status] }
      ]
    },
    "marketplace" => {
      operations: [
        { name: "create_order", args: { settings: {}, args: { merchant_id: "merchant-1", platform: "ifood",
                                                             items_count: 2, total_amount: 24.68 } },
          payload: :data, payload_keys: %i[order_num merchant_id platform status] },
        { name: "update_order", args: { settings: {}, args: { order_num: 1234, status: "confirmed" } },
          payload: :data, payload_keys: %i[order_num status] },
        { name: "cancel_order", args: { settings: {}, args: { order_num: 1234, merchant_id: "merchant-1" } },
          payload: :data, payload_keys: %i[order_num merchant_id status] }
      ]
    },
    "maps" => {
      operations: [
        { name: "geocode", args: { settings: {}, args: { address: "Rua das Flores, 100" } },
          payload: :data, payload_keys: %i[address lat lng accuracy] },
        { name: "distance", args: { settings: {}, args: { origin: "A", destination: "B" } },
          payload: :data, payload_keys: %i[origin destination meters km] }
      ],
      negative: { mode: :raises, error: ArgumentError, name: "geocode",
                  args: { settings: {}, args: { address: "" } } }
    }
  }.freeze
end

RSpec.shared_examples "a conforming adapter" do |adapter_key|
  adapter = Adapters::ADAPTERS.fetch(adapter_key)
  cases = AdapterConformance::CASES.fetch(adapter_key)

  def expect_conforming_result(result, payload:, payload_keys:)
    aggregate_failures "conforming result shape" do
      expect(result).to be_a(Hash)
      expect(result.keys).to all(be_a(Symbol))
      expect([ true, false ]).to include(result[:success])
      expect(result[:message]).to be_a(String)
      expect(result[:message].strip).not_to be_empty
      expect(result.keys - AdapterConformance::ALLOWED_KEYS).to be_empty

      case payload
      when :metadata, :data
        expect(result[payload]).to be_a(Hash)
        expect(result[payload].keys).to all(be_a(Symbol))
        expect(result[payload].keys).to include(*payload_keys)
      when :cost
        expect(result[:cost]).to be_a(Numeric)
      end
    end
  end

  describe "adapter #{adapter_key.inspect} (#{adapter})" do
    cases[:operations].each do |operation|
      it "returns the documented shape from .#{operation[:name]}" do
        result = adapter.public_send(operation[:name], **operation[:args])

        if operation[:collection]
          aggregate_failures "collection result" do
            expect(result).to be_an(Array)
            expect(result).not_to be_empty
          end
          result.each do |item|
            expect_conforming_result(item, payload: operation[:payload], payload_keys: operation[:payload_keys])
          end
        else
          expect_conforming_result(result, payload: operation[:payload], payload_keys: operation[:payload_keys])
        end
      end
    end

    if cases[:negative]
      negative = cases[:negative]

      it "handles bad input the documented way (.#{negative[:name]}, #{negative[:mode]})" do
        call = -> { adapter.public_send(negative[:name], **negative[:args]) }

        if negative[:mode] == :raises
          expect(&call).to raise_error(negative.fetch(:error))
        else
          result = call.call
          result = result.first if negative[:collection]
          aggregate_failures "documented failure result" do
            expect(result[:success]).to be(false)
            expect(result[:message]).to be_a(String)
            expect(result[:message].strip).not_to be_empty
          end
        end
      end
    end
  end
end
