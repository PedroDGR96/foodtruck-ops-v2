require "open3"

# Exercises the project-local cop through the real RuboCop entry point (the same
# path `bin/gate` and `bin/ci` use), so it also proves the `.rubocop.yml` wiring.
#
# The cop's "fires" case is fed over stdin against an app/services path: the
# cop's Include is scoped to app/services/**/*.rb, so an out-of-tree fixture
# file would never be inspected. The two real services below are the ticket's
# known pair: DailyReport#shifts USED to return a lazy relation that escaped
# inside the returned Hash — it materializes with .to_a now (T13-B);
# CustomerHistory#orders always materialized.
RSpec.describe "Custom/TenantRelationMaterialization" do
  LAZY_ESCAPE = <<~RUBY
    class LazyRelationEscape
      def report(window)
        { shifts: shifts(window) }
      end

      def shifts(window)
        business.cash_registers.where(opened_at: window).order(opened_at: :asc)
      end
    end
  RUBY

  def lint(path)
    Open3.capture2e(
      { "RAILS_ENV" => "test" },
      "bundle", "exec", "rubocop",
      "--only", "Custom/TenantRelationMaterialization",
      "--no-color", path
    ).first
  end

  def lint_source(path, source)
    Open3.capture2e(
      { "RAILS_ENV" => "test" },
      "bundle", "exec", "rubocop",
      "--only", "Custom/TenantRelationMaterialization",
      "--no-color", "--stdin", path,
      stdin_data: source
    ).first
  end

  it "flags the lazy relation escaping a service method" do
    output = lint_source("app/services/lazy_fixture.rb", LAZY_ESCAPE)

    expect(output).to include("Custom/TenantRelationMaterialization")
    expect(output).to match(/lazy_fixture\.rb:\d+/)
    expect(output).to include("shifts")
  end

  it "leaves DailyReport alone now that shifts materializes with .to_a" do
    output = lint("app/services/daily_report.rb")

    expect(output).not_to include("Custom/TenantRelationMaterialization")
  end

  it "leaves CustomerHistory alone because it materializes with .to_a" do
    output = lint("app/services/customer_history.rb")

    expect(output).not_to include("Custom/TenantRelationMaterialization")
  end
end
