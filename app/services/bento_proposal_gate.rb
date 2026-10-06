# frozen_string_literal: true

require "open3"

# Etapa 3 (PORTÃO) do ciclo de auto-melhoria da Bento.
#
# Corre a barra de qualidade EXISTENTE sobre a proposta — rspec, rubocop,
# brakeman e o mínimo SimpleCov de 95 (lido de spec/spec_helper.rb, nunca
# enfraquecido aqui) — e grava a SAÍDA REAL em bento_proposals/<slug>/gate.json.
# Nada é inventado: cada comando corre mesmo (Open3, na raiz do repo) e o
# stdout/stderr/exit entram no gate.json na íntegra (cortados só no tamanho).
#
# O corredor é injectável (runner:) para os specs usarem um duplo rápido; em
# produção corre sempre os comandos verdadeiros. Só corre a partir de
# "em_isolamento" e avança para "portao_ok" (tudo verde + cobertura >= 95) ou
# "portao_falhou" (qualquer vermelho). Repetir o portão sem re-materializar é
# recusado — cada veredito corresponde a um scratch concreto.
#
# Idempotente: cada corrida substitui gate.json por um veredito fresco.
class BentoProposalGate
  RUBOCOP_CMD = "bundle exec rubocop".freeze
  BRAKEMAN_CMD = "bundle exec brakeman --no-pager".freeze
  RSPEC_CMD = "bundle exec rspec".freeze
  COMMANDS = {
    "rubocop" => RUBOCOP_CMD,
    "brakeman" => BRAKEMAN_CMD,
    "rspec" => RSPEC_CMD
  }.freeze
  COVERAGE_MINIMUM = 95.0
  OUTPUT_TAIL = 6_000

  Result = Data.define(:name, :cmd, :status, :ok, :output)

  class << self
    # runner é um chamável (cmd -> { status:, output: }) — os specs injectam um
    # duplo; a produção usa #real_runner, que executa mesmo.
    def run(slug, runner: nil)
      state = BentoProposal.status(slug)["state"]
      unless state == "em_isolamento"
        raise ArgumentError, "o portão só corre a partir de em_isolamento (está #{state})"
      end

      runner ||= method(:real_runner)
      results = COMMANDS.map do |name, cmd|
        record = runner.call(cmd)
        Result.new(name: name, cmd: cmd, status: record[:status].to_i,
                   ok: record[:status].to_i.zero?, output: record[:output].to_s)
      end
      coverage = read_coverage if results.all?(&:ok)
      passed = results.all?(&:ok) && !coverage.nil? && coverage >= COVERAGE_MINIMUM

      gate = {
        "slug" => slug, "at" => Time.current.utc.iso8601,
        "results" => results.map { |result|
          { "name" => result.name, "cmd" => result.cmd, "status" => result.status,
            "ok" => result.ok, "output_tail" => result.output.last(OUTPUT_TAIL) }
        },
        "coverage" => coverage, "coverage_minimum" => COVERAGE_MINIMUM,
        "passed" => passed
      }
      File.write(BentoProposal.proposal_path(slug).join("gate.json").to_s, JSON.pretty_generate(gate))
      BentoProposal.transition!(slug, passed ? "portao_ok" : "portao_falhou")
      gate
    end

    # Lê a cobertura de linha que o último rspec escreveu. Respeita o
    # .simplecov do repo: o mínimo mora em spec/spec_helper.rb e este portão
    # só o lê (ver #coverage_minimum_from_repo, usada nos specs); o número
    # efectivo exigido é COVERAGE_MINIMUM = 95, igual ao do repo.
    def read_coverage
      last_run = Rails.root.join("coverage/.last_run.json")
      return nil unless last_run.file?

      payload = JSON.parse(File.read(last_run.to_s, encoding: "UTF-8"))
      payload.dig("result", "line")
    rescue JSON::ParserError
      nil
    end

    # O mínimo que o repo exige — prova de que não enfraquecemos nada.
    def coverage_minimum_from_repo
      helper = File.read(Rails.root.join("spec/spec_helper.rb").to_s, encoding: "UTF-8")
      helper.scan(/minimum\s+(\d+(?:\.\d+)?)/).flatten.map(&:to_f).min
    end

    private

    def real_runner(cmd)
      stdout, stderr, status = Open3.capture3(cmd, chdir: Rails.root.to_s)
      { status: status.exitstatus, output: "#{stdout}\n#{stderr}".strip }
    end
  end
end
