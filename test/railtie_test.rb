require_relative "test_helper"
require "json"
require "open3"
require "rbconfig"

# Boots a real Rails application in a child process. The rest of the suite runs in one process
# and proves the gem works without Rails, so Rails must never be loaded into it.
class RailtieTest < Minitest::Test
  APPLICATION = <<~RUBY.freeze
    require "json"
    require "logger"
    require "rails"
    require "parallel_minion" # Before the application, as Bundler.require loads it

    class RailtieTestApplication < Rails::Application
      config.eager_load      = false
      config.logger          = Logger.new(nil)
      config.secret_key_base = "railtie_test"

      allow_concurrency = JSON.parse(ENV.fetch("ALLOW_CONCURRENCY"))
      case ENV.fetch("SET_IN")
      when "application"
        config.allow_concurrency = allow_concurrency
      when "initializer"
        # Runs after every railtie's initializers, as a file in config/initializers does
        initializer("railtie_test.allow_concurrency") { config.allow_concurrency = allow_concurrency }
      when "after_initialize"
        config.after_initialize { config.allow_concurrency = allow_concurrency }
      end

      # A minion created while the application boots, after the railtie's initializers
      initializer("railtie_test.boot_minion") do
        config.x.boot_minion = ParallelMinion::Minion.new(description: "Boot") { Rails.application.executor.active? }
      end
    end

    Rails.application.initialize!

    # A minion created inside the executor, as a request creates one
    outcome = Rails.application.executor.wrap do
      minion = ParallelMinion::Minion.new(description: "Test", timeout: 2_000) { :ran }
      { result: minion.result, timed_out: minion.timed_out? }
    end
    puts JSON.generate(
      outcome.merge(
        executor:         ParallelMinion::Minion.executor.equal?(Rails.application.executor),
        boot_in_executor: Rails.application.config.x.boot_minion.result
      )
    )
  RUBY

  # A string, since the railtie is never loaded in this process
  describe "ParallelMinion::Railtie" do
    def boot(allow_concurrency, set_in: "application")
      output, status = Open3.capture2e(
        {"ALLOW_CONCURRENCY" => JSON.generate(allow_concurrency), "SET_IN" => set_in},
        RbConfig.ruby, "-I", File.expand_path("../lib", __dir__), "-e", APPLICATION
      )

      assert_predicate status, :success?, output
      JSON.parse(output.lines.last, symbolize_names: true)
    end

    it "run minions inside the application executor" do
      outcome = boot(true)

      assert outcome[:executor], "Expected Minion.executor to be the application executor"
      assert_equal({result: "ran", timed_out: false}, outcome.slice(:result, :timed_out))
      assert outcome[:boot_in_executor], "Expected a minion created while booting to run inside the executor"
    end

    # Rails then runs one executor block at a time, and the minion's caller is already in one
    it "run minions outside the executor when the application disallows concurrency" do
      outcome = boot(false)

      assert_equal({result: "ran", timed_out: false}, outcome.slice(:result, :timed_out))
      refute outcome[:executor], "Expected Minion.executor to be left unset"
      refute outcome[:boot_in_executor], "Expected a minion created while booting to run outside the executor"
    end

    # Rails reads it after the application's initializers, which run after the railtie's own
    it "run minions outside the executor when an initializer disallows concurrency" do
      outcome = boot(false, set_in: "initializer")

      assert_equal({result: "ran", timed_out: false}, outcome.slice(:result, :timed_out))
      refute outcome[:executor], "Expected Minion.executor to be withdrawn"
    end

    # Rails reads it after every after_initialize hook
    it "run minions outside the executor when an after_initialize hook disallows concurrency" do
      outcome = boot(false, set_in: "after_initialize")

      assert_equal({result: "ran", timed_out: false}, outcome.slice(:result, :timed_out))
      refute outcome[:executor], "Expected Minion.executor to be withdrawn"
    end
  end
end
