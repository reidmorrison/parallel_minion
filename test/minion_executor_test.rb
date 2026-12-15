require_relative "test_helper"
require "active_support"
require "active_support/executor"
require "active_support/current_attributes"
require "active_support/dependencies"
require "tmpdir"
require "zeitwerk"

# Must be a named constant, ActiveSupport::CurrentAttributes keys its instances by class name
class ExecutorTestCurrent < ActiveSupport::CurrentAttributes
  attribute :tenant
end

# Exercises the Rails executor integration without loading Rails, by supplying an executor
# directly. Under Rails the railtie assigns Rails.application.executor to the same setting.
class MinionExecutorTest < Minitest::Test
  describe ParallelMinion::Minion do
    # Anonymous is fine here, ActiveSupport::ExecutionWrapper keys itself by object_id
    let(:executor) { Class.new(ActiveSupport::Executor) }

    before do
      ParallelMinion::Minion.enabled = true
    end

    after do
      ParallelMinion::Minion.executor         = nil
      ParallelMinion::Minion.context_handlers = []
      ExecutorTestCurrent.reset
    end

    def drain(queue)
      Array.new(queue.size) { queue.pop }
    end

    it "run the minion inside the executor" do
      events = Queue.new
      executor.to_run { events << :run }
      executor.to_complete { events << :complete }
      ParallelMinion::Minion.executor = executor

      minion = ParallelMinion::Minion.new(description: "Test") do
        events << :task
        42
      end

      assert_equal 42, minion.result
      assert_equal %i[run task complete], drain(events)
    end

    it "complete the executor when the minion raises" do
      events = Queue.new
      executor.to_complete { events << :complete }
      ParallelMinion::Minion.executor = executor

      minion = ParallelMinion::Minion.new(description: "Test") { raise "An exception" }

      assert_raises RuntimeError do
        minion.result
      end
      assert_equal %i[complete], drain(events)
    end

    it "use the executor configured when the minion was created, not a later one" do
      events = Queue.new
      executor.to_complete { events << :complete }

      # A new thread does not necessarily reach the body of the minion before `Minion.new`
      # returns. Reading the executor setting in there rather than in the calling thread
      # swept a minion created without an executor into one configured moments later.
      minion = ParallelMinion::Minion.new(description: "Test") { 42 }
      ParallelMinion::Minion.executor = executor

      assert_equal 42, minion.result
      assert_empty drain(events)
    end

    it "apply context handlers inside the executor" do
      # Rails resets CurrentAttributes from both executor hooks, so a handler applied
      # outside the executor would have its value wiped before the task ever saw it.
      executor.to_run { ExecutorTestCurrent.reset }
      executor.to_complete { ExecutorTestCurrent.reset }
      ParallelMinion::Minion.executor = executor

      ParallelMinion::Minion.register_context(
        capture: -> { ExecutorTestCurrent.attributes.dup },
        around:  ->(attributes, &block) { ExecutorTestCurrent.set(**attributes, &block) }
      )
      ExecutorTestCurrent.tenant = "acme"

      minion = ParallelMinion::Minion.new(description: "Test") { ExecutorTestCurrent.tenant }

      assert_equal "acme", minion.result
    end

    it "carry Current as it was when the minion was created, as the documented handler does" do
      gate = Thread::Queue.new
      # Registered first, so it is outermost and holds the minion back until the caller has
      # moved on, the way a busy scheduler can
      ParallelMinion::Minion.register_context(capture: -> {}, around: ->(_, &block) { gate.pop && block.call })
      ParallelMinion::Minion.register_context(
        capture: -> { ExecutorTestCurrent.attributes.dup },
        around:  ->(attributes, &block) { ExecutorTestCurrent.set(**attributes, &block) }
      )
      ExecutorTestCurrent.tenant = "acme"

      minion = ParallelMinion::Minion.new(description: "Test") { ExecutorTestCurrent.tenant }
      # Before Rails 8.1 `attributes` is the live hash, so without the dup the minion would see this
      # tenant instead. From 8.1 it returns a copy, and this passes either way.
      ExecutorTestCurrent.tenant = "globex"
      gate << :go

      assert_equal "acme", minion.result
    end

    it "run without an executor when none is configured" do
      assert_nil ParallelMinion::Minion.executor

      minion = ParallelMinion::Minion.new(description: "Test") { 42 }

      assert_equal 42, minion.result
    end

    it "not wrap an inline minion, whose thread already has the caller's context" do
      events = Queue.new
      executor.to_run { events << :run }
      ParallelMinion::Minion.executor = executor

      minion = ParallelMinion::Minion.new(description: "Test", enabled: false) { 42 }

      assert_equal 42, minion.result
      assert_empty drain(events)
    end

    # #result waits holding the caller's share of the reloading interlock. That only deadlocks if
    # the minion needs the load lock, which the classic autoloader took and Zeitwerk never does.
    it "let a minion autoload while its caller waits holding the reloading interlock" do
      # What railties registers on the application executor when reloading is enabled
      interlock_hook = Module.new do
        def self.run
          ActiveSupport::Dependencies.interlock.start_running
        end

        def self.complete(_state)
          ActiveSupport::Dependencies.interlock.done_running
        end
      end
      executor.register_hook(interlock_hook, outer: true)
      ParallelMinion::Minion.executor = executor

      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "executor_test_autoloaded.rb"), "module ExecutorTestAutoloaded; end\n")
        loader = Zeitwerk::Loader.new
        loader.push_dir(dir)
        loader.enable_reloading
        loader.setup

        begin
          minion = executor.wrap do
            ParallelMinion::Minion.new(description: "Test", timeout: 2_000) { ExecutorTestAutoloaded.name }.
              tap(&:result)
          end

          refute_predicate minion, :timed_out?
          assert_equal "ExecutorTestAutoloaded", minion.result
        ensure
          loader.unload
          loader.unregister
        end
      end
    end
  end
end
