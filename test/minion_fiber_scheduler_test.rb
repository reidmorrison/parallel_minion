require_relative "test_helper"
require "active_support"
require "active_support/executor"
require "active_support/current_attributes"
require "active_support/dependencies"
# Async needs CRuby, as Falcon does, since its io-event dependency does not build on JRuby
require "async" unless RUBY_ENGINE == "jruby"

# Must be a named constant, ActiveSupport::CurrentAttributes keys its instances by class name
class FiberSchedulerTestCurrent < ActiveSupport::CurrentAttributes
  attribute :tenant
end

# Falcon serves each request on its own fiber, many of them on one thread, under a Fiber
# scheduler. A minion created there is still a thread. These tests cover what that thread has to
# get right for the request fibers sharing the caller's thread: waiting in #result has to yield to
# the scheduler rather than stall every request on the thread, and context has to be captured from
# the calling fiber rather than from the thread.
#
# Only the threaded path is exercised. An inline minion runs in the calling fiber, so the
# scheduler never sees it.
class MinionFiberSchedulerTest < Minitest::Test
  describe ParallelMinion::Minion do
    before do
      skip "Async needs CRuby, its io-event dependency does not build on JRuby" if RUBY_ENGINE == "jruby"

      ParallelMinion::Minion.enabled = true
    end

    after do
      ParallelMinion::Minion.executor         = nil
      ParallelMinion::Minion.context_handlers = []
    end

    it "let other fibers run while #result waits" do
      Sync do |task|
        gate = Thread::Queue.new
        # Can only run once the calling fiber yields to the scheduler. Were #result to block the
        # thread instead, the gate would stay shut and the minion would run out its timeout.
        task.async do
          sleep 0.01
          gate << :open
        end

        minion = ParallelMinion::Minion.new(gate, description: "Test", timeout: 5_000, &:pop)

        assert_equal :open, minion.result
        refute_predicate minion, :timed_out?
      end
    end

    it "time out while waiting under the scheduler" do
      gate = Thread::Queue.new
      Sync do
        minion = ParallelMinion::Minion.new(gate, description: "Test", timeout: 50, &:pop)

        assert_nil minion.result
        assert_predicate minion, :timed_out?
      end
    ensure
      gate << :open
    end

    it "terminate a timed out minion with :on_timeout under the scheduler" do
      Sync do
        minion = ParallelMinion::Minion.new(description: "Test", timeout: 50, on_timeout: Timeout::Error) { sleep 1 }

        assert_nil minion.result
        # Give time for thread to terminate
        sleep 0.1

        assert_instance_of Timeout::Error, minion.exception
        assert_predicate minion, :completed?
      end
    end

    it "capture thread locals and tags from the fiber creating the minion" do
      ParallelMinion::Minion.register_context(
        capture: -> { Thread.current[:request_id] },
        around:  lambda { |request_id, &block|
          Thread.current[:request_id] = request_id
          block.call
        }
      )

      Sync do |task|
        # Thread.current[...] and SemanticLogger tags are fiber local, so each request fiber
        # holds its own, while both run on the same thread at the same time
        requests = %w[first second].map do |request_id|
          task.async do
            Thread.current[:request_id] = request_id
            SemanticLogger.tagged(request_id) do
              # Let the other request set its own values first, so that values shared by the
              # whole thread would show up as the wrong request's here
              sleep 0.01
              ParallelMinion::Minion.new(description: "Test") do
                [Thread.current[:request_id], SemanticLogger.tags]
              end.result
            end
          end
        end

        assert_equal [["first", ["first"]], ["second", ["second"]]], requests.map(&:wait)
      end
    end

    it "keep the caller's share of the reloading interlock while #result waits" do
      # Only a minion in the executor ever yielded the interlock, as it does under Rails
      ParallelMinion::Minion.executor = Class.new(ActiveSupport::Executor)
      interlock = ActiveSupport::Dependencies.interlock
      # On a thread of its own, so that a leaked share is not held by the test thread. It would
      # still stay in the process wide interlock, which no other test takes exclusively.
      shares = Thread.new do
        Sync do |task|
          # Two overlapping requests on one thread, each holding a share as the Rails executor does
          # when reloading is enabled. Rails counts shares per thread, so had #result yielded its
          # shares, it would have given up the other request's too, and restored them only after
          # that request had already tried to return its share, leaving one behind for good.
          other   = task.async { interlock.running { sleep 0.05 } }
          waiting = task.async { interlock.running { ParallelMinion::Minion.new(description: "Test") { sleep 0.1 }.result } }
          [waiting, other].each(&:wait)
        end
        held = nil
        interlock.raw_state { |state| held = state.dig(Thread.current, :sharing) }
        held
      end.value

      assert_equal 0, shares.to_i
    end

    # Rails requires `config.active_support.isolation_level = :fiber` under Falcon, which keeps
    # CurrentAttributes and the ActiveRecord connection per fiber rather than per thread.
    describe "with ActiveSupport fiber isolation" do
      before do
        @isolation_level = ActiveSupport::IsolatedExecutionState.isolation_level
        ActiveSupport::IsolatedExecutionState.isolation_level = :fiber

        # The same reset hooks the Rails railtie registers on the application executor
        executor = Class.new(ActiveSupport::Executor)
        executor.to_run { FiberSchedulerTestCurrent.reset }
        executor.to_complete { FiberSchedulerTestCurrent.reset }
        ParallelMinion::Minion.executor = executor

        ParallelMinion::Minion.register_context(
          capture: -> { FiberSchedulerTestCurrent.attributes.dup },
          around:  ->(attributes, &block) { FiberSchedulerTestCurrent.set(**attributes, &block) }
        )
      end

      after do
        # Unset when the outer before skipped, since this before then never ran
        ActiveSupport::IsolatedExecutionState.isolation_level = @isolation_level if @isolation_level
      end

      it "carry each request fiber's CurrentAttributes, and leave the caller's intact" do
        Sync do |task|
          requests = %w[acme globex].map do |tenant|
            task.async do
              FiberSchedulerTestCurrent.tenant = tenant
              # Let the other request set its tenant first, as in the test above
              sleep 0.01
              seen = ParallelMinion::Minion.new(description: "Test") { FiberSchedulerTestCurrent.tenant }.result
              [seen, FiberSchedulerTestCurrent.tenant]
            end
          end

          assert_equal [%w[acme acme], %w[globex globex]], requests.map(&:wait)
        end
      end
    end
  end
end
