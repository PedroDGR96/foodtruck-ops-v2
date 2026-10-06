require_relative "boot"

require "rails"
# Pick the frameworks you want:
require "active_model/railtie"
require "active_job/railtie"
require "active_record/railtie"
require "active_storage/engine"
require "action_controller/railtie"
require "action_mailer/railtie"
require "action_mailbox/engine"
require "action_text/engine"
require "action_view/railtie"
require "action_cable/engine"
# require "rails/test_unit/railtie"

# Require the gems listed in Gemfile, including any gems
# you've limited to :test, :development, or :production.
Bundler.require(*Rails.groups)

require_relative "../app/middleware/tenant_middleware"
require_relative "../app/middleware/token_auth_middleware"
require_relative "../app/middleware/request_body_limiter"

module App
  class Application < Rails::Application
    # Initialize configuration defaults for originally generated Rails version.
    config.load_defaults 8.1

    # Please, add to the `ignore` list any other `lib` subdirectories that do
    # not contain `.rb` files, or that should not be reloaded or eager loaded.
    # Common ones are `templates`, `generators`, or `middleware`, for example.
    config.autoload_lib(ignore: %w[assets tasks generators])
    config.active_job.queue_adapter = :sidekiq
    # Never write job arguments to the log. `ActiveJob::LogSubscriber` emits
    # "Performing <Job> ... with arguments: <args.inspect>" whenever
    # `log_arguments?` is true, and it defaults to true. `BentoPromptJob`
    # carries the entire generation payload as an argument -- system block,
    # whole message history, memory blocks, shared-file manifest -- so every
    # single turn wrote the full conversation to STDOUT, which
    # `config/environments/production.rb` sends to the container's json-file
    # log. That is the whole conversation, in plaintext, on disk, for every
    # message ever sent. The args are also serialised into Redis, so this
    # setting closes the log copy but not the in-flight Redis copy; the
    # remaining fix is to enqueue ids instead of a payload.
    #
    # Debugging does not lose what it needs: the job logs its own state at
    # every step that matters (tool counts, budget escalations, self-note
    # outcomes, rotation) -- never the prompt.
    config.active_job.log_arguments = false
    config.active_record.schema_format = :sql
    # ActiveStorage's post-commit `touch_attachments` preloads the polymorphic
    # `record` (BentoFile), but that SELECT runs after the `with_business`
    # transaction has committed and `SET LOCAL app.business_id` has expired --
    # the RLS tenant_isolation policy then evaluates the empty GUC as
    # `::uuid` and raises `invalid input syntax for type uuid: ""`. We never
    # touch records when a blob file is touched, so skip that preload.
    config.active_storage.touch_attachment_records = false
    config.middleware.insert_after Warden::Manager, TokenAuthMiddleware
    config.middleware.insert_after TokenAuthMiddleware, TenantMiddleware
    config.middleware.insert 0, RequestBodyLimiter,
                            limit: -> { BentoFile::LIMIT_BYTES },
                            limits: {
                              "/v1/chat/files" => -> { BentoFile::LIMIT_BYTES },
                              "/v1/chat/transcribe" => -> { BentoChatController::TRANSCRIPTION_LIMIT_BYTES }
                            },
                            paths: [ "/v1/chat/files", "/v1/chat/transcribe" ]

    # The application is fully Brazilian Portuguese: default locale, all
    # user-facing strings, money (BRL) and date/time formats.
    config.i18n.default_locale = :"pt-BR"
    config.i18n.available_locales = %i[en] + [ :"pt-BR" ]

    # Load routes at boot so Devise mappings exist before the Warden::Manager is
    # first built; otherwise request-time proxies dup a config that has no scope
    # strategies registered (see config/initializers/devise_warden_fix.rb).
    config.after_initialize do
      Rails.application.reload_routes!
    end

    # Configuration for the application, engines, and railties goes here.
    #
    # These settings can be overridden in specific environments using the files
    # in config/environments, which are processed later.
    #
    # config.time_zone = "Central Time (US & Canada)"
    # config.eager_load_paths << Rails.root.join("extras")

    # Don't generate system test files.
    config.generators.system_tests = nil
  end
end
