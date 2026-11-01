class DailyReport
  Row = Struct.new(:product_name, :quantity, :total, keyword_init: true)

  def self.call(business, date = nil)
    new(business, date).to_h
  end

  def initialize(business, date = nil)
    @business = business
    @date = date
  end

  def to_h
    window = BusinessDay.window(business, date)
    orders = base_orders(window)

    {
      date: date,
      window: window,
      total_count: orders.count,
      gross_total: money(orders.sum(:total)),
      refund_total: money(refund_total(window)),
      by_method: by_method(orders),
      by_product: by_product(orders),
      shifts: shifts(window)
    }
  end

  private

  attr_reader :business, :date

  # The report's aggregates go through the same rounding point Payment#amount
  # does, so a report total and the rows it was built from always agree on
  # scale and rounding mode.
  def money(value)
    MoneyRounding.round(value)
  end

  def base_orders(window)
    business.orders.purchases.where(created_at: window)
  end

  def refund_total(window)
    business.orders.where(status: :refunded, created_at: window).sum(:total)
  end

  def by_method(orders)
    Payment.where(order_id: orders.select(:id), status: :succeeded)
           .group(:method)
           .sum(:amount)
           .transform_values { |amount| money(amount) }
  end

  def by_product(orders)
    OrderItem.where(order_id: orders.select(:id))
             .group(:product_name)
             .pluck(:product_name, Arel.sql("SUM(quantity)"), Arel.sql("SUM(line_total)"))
             .map { |name, qty, total| Row.new(product_name: name, quantity: qty, total: money(total)) }
             .sort_by { |row| -row.total }
  end

  def shifts(window)
    business.cash_registers
            .where("opened_at < ? AND (closed_at IS NULL OR closed_at > ?)", window.last, window.first)
            .order(opened_at: :asc)
            .to_a
  end
end
