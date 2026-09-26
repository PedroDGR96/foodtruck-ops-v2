# Runtime snapshot for the console status line. The bar at the top of the
# terminal ("── build … · spares … · 0 na fila") is read by Bento at prompt
# time too — create() appends BentoSystemBlock's RUNTIME_SEPARATOR block with
# this same line, so the model can check what it is running against. The parent
# of the current request always runs through the per-request tenant block, so
# Current.business is set and the AR queries stay inside RLS.
class BentoStatus
  def self.line
    new.line
  end

  def self.summary
    new.summary
  end

  # The /status endpoint payload — machine-readable, same facts as #line.
  def summary
    {
      "build" => BentoBuild::SHA,
      "business" => Current.business&.name.to_s,
      "host" => Current.business&.id.to_s[0, 8],
      "upstream" => upstream_models,
      "pending" => pending_count,
      "now" => Time.current.utc.iso8601
    }
  end

  def line
    pending = pending_count
    parts = [ "build #{BentoBuild::SHA}" ]
    parts << "spares #{upstream_models.size}"
    parts << (pending.positive? ? "#{pending} na fila" : "ocioso")
    "── #{parts.join(" · ")}"
  end

  private

  # The spare chain the FallbackClient actually resolves at call time (same
  # ENV the web process boots with), model names only.
  def upstream_models
    LmStudio::FallbackClient.from_env.spares.map { |spec| spec[:model] }
  end

  # User rows still waiting on the worker within the last day.
  def pending_count
    BentoMessage.where(role: "user")
                .where(generation_status: %w[queued running])
                .where(created_at: 1.day.ago..)
                .count
  end
end
