class Payment < ApplicationRecord
  include BusinessScoped
  include TenantChild

  enum :method, { cash: "cash", pix: "pix", card: "card" }
  enum :status, { succeeded: "succeeded", refunded: "refunded" }, default: :succeeded

  belongs_to :order
  belongs_to :cash_register, optional: true

  validates :amount, numericality: { greater_than: 0 }
  validates_parent_business_for :order, :cash_register
  validate :cannot_exceed_order_balance

  # Every payment write funnels through here — the checkout controller, the POS,
  # OrderLifecycle — so this is the one place a Payment amount is quantized.
  # Quantizing on assignment rather than before_save matters: it means
  # `cannot_exceed_order_balance` below, and anything else reading `amount`
  # during the validation phase, sees the value that will actually be stored.
  # Letting Postgres round it on insert instead would leave the model's view of
  # the amount one half-cent away from the row it persisted.
  def amount=(value)
    self[:amount] = MoneyRounding.round(value)
  end

  scope :successful, -> { where(status: :succeeded) }

  private

  def cannot_exceed_order_balance
    return if order.nil?

    paid_so_far = order.payments.successful.where.not(id: id).sum(:amount)
    if amount.present? && (paid_so_far + amount) > order.total
      errors.add(:amount, :exceeds_order_total)
    end
  end
end
