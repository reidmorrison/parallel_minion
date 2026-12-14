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

    class RailtieTestApplication < Rails::Application
      config.eager_load        = false
      config.logger            = Logger.new(nil)
      config.secret_key_base   = "railtie_test"
      config.allow_concurrency = JSON.parse(ENV.fetch("ALLOW_CONCURRENCY"))
    end

    require "parallel_minion" # After Rails, so that the railtie loads
    Rails.application.initialize!

    # A minion created inside the executor, as a request creates one
    outcome = Rails.application.executor.wrap do
      minion = ParallelMinion::Minion.new(description: "Test", timeout: 2_000) { :ran }
      { result: minion.result, timed_out: minion.timed_out? }
    end
    puts JSON.generate(outcome.merge(executor: ParallelMinion::Minion.executor.equal?(Rails.application.executor)))
  RUBY

  # A string, since the railtie is never loaded in this process
  describe "ParallelMinion::Railtie" do
    def boot(allow_concurrency)
      output, status = Open3.capture2e(
        {"ALLOW_CONCURRENCY" => JSON.generate(allow_concurrency)},
        RbConfig.ruby, "-I", File.expand_path("../lib", __dir__), "-e", APPLICATION
      )

      assert_predicate status, :success?, output
      JSON.parse(output.lines.last, symbolize_names: true)
    end

    it "run minions inside the application executor" do
      outcome = boot(true)

      assert outcome[:executor], "Expected Minion.executor to be the application executor"
      assert_equal({result: "ran", timed_out: false}, outcome.slice(:result, :timed_out))
    end

    # Rails then runs one executor block at a time, and the minion's caller is already in one
    it "run minions outside the executor when the application disallows concurrency" do
      outcome = boot(false)

      assert_equal({result: "ran", timed_out: false}, outcome.slice(:result, :timed_out))
      refute outcome[:executor], "Expected Minion.executor to be left unset"
    end
  end
end
