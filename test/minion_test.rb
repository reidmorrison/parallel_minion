require_relative "test_helper"

# Test ParallelMinion standalone without Rails
# Run this test standalone to verify it has no Rails dependencies
class MinionTest < Minitest::Test
  describe ParallelMinion::Minion do
    let(:logger) do
      l      = SemanticLogger::Test::CaptureLogEvents.new
      l.name = "Minion"
      l
    end

    [false, true].each do |enabled|
      describe enabled ? "enabled" : "disabled" do
        before do
          ParallelMinion::Minion.enabled = enabled
        end

        after do
          ParallelMinion::Minion.context_handlers = []
          Thread.current[:tenant] = nil
        end

        it "without parameters" do
          minion = ParallelMinion::Minion.new { 196 }

          assert_equal 196, minion.result
        end

        it "with a description" do
          minion = ParallelMinion::Minion.new(description: "Test") { 197 }

          assert_equal 197, minion.result
        end

        it "with an argument" do
          p1     = {name: 198}
          minion = ParallelMinion::Minion.new(p1, description: "Test") do |v|
            v[:name]
          end

          assert_equal 198, minion.result
        end

        it "raise exception" do
          minion = ParallelMinion::Minion.new(description: "Test") { raise "An exception" }
          assert_raises RuntimeError do
            minion.result
          end
        end

        # TODO: Blocks still have access to their original scope if variables cannot be
        #      resolved first by the parameters, then by the values in Minion itself
        #        it 'not have access to local variables' do
        #          name = 'Jack'
        #          minion = ParallelMinion::Minion.new(description: 'Test') { puts name }
        #          assert_raises NameError do
        #            minion.result
        #          end
        #        end

        it "run minion" do
          hash   = {value: 23}
          value  = 47
          minion = ParallelMinion::Minion.new(hash, description: "Test") do |h|
            value     = 321
            h[:value] = 123
            456
          end

          assert_equal 456, minion.result
          assert_equal 123, hash[:value]
          assert_equal 321, value
        end

        it "copy across logging tags" do
          minion = nil
          SemanticLogger.tagged("TAG") do
            assert_equal "TAG", SemanticLogger.tags.last
            minion = ParallelMinion::Minion.new(description: "Tag Test") do
              logger.info "Tag Test"
              logger.tags.last
            end
          end

          assert_equal "TAG", minion.result
        end

        it "copy across named tags" do
          minion = nil
          SemanticLogger.named_tagged(tag: "TAG") do
            assert_equal({tag: "TAG"}, SemanticLogger.named_tags)
            minion = ParallelMinion::Minion.new(description: "Named Tags Test") do
              logger.info "Named Tags Test"
              SemanticLogger.named_tags
            end
          end

          assert_equal({tag: "TAG"}, minion.result)
        end

        it "copy across tags and named tags" do
          SemanticLogger.tagged("TAG") do
            SemanticLogger.named_tagged(tag: "TAG") do
              assert_equal({tag: "TAG"}, SemanticLogger.named_tags)
              assert_equal "TAG", SemanticLogger.tags.last
              minion = ParallelMinion::Minion.new(description: "Tags Test") do
                logger.info "Tags Test"
                [SemanticLogger.named_tags, SemanticLogger.tags.last]
              end

              assert_equal({tag: "TAG"}, minion.result.first)
              assert_equal "TAG", minion.result.last
            end
          end
        end

        it "copy across the silence level" do
          minion = SemanticLogger.silence(:error) do
            ParallelMinion::Minion.new(description: "Silence Test") { logger.info? }
          end

          refute minion.result
        end

        it "logs messages" do
          minion = nil
          ParallelMinion::Minion.stub(:logger, logger) do
            minion = ParallelMinion::Minion.new({}, description: "Test", metric: "model/method") do |_h|
              sleep 1
              1234
            end
            minion.result
          end

          messages = minion.logger.events
          name     = enabled ? "Minion" : "Inline"
          count    = enabled ? 3 : 2

          assert_equal count, messages.count, messages
          assert_equal "Started Test", messages[0].message
          assert_equal :info, messages[0].level
          assert_equal name, messages[0].name

          assert_equal "Completed Test", messages[1].message
          assert_equal :info, messages[1].level
          assert_equal "model/method", messages[1].metric
          assert_equal name, messages[1].name

          if enabled
            assert_equal "Waited for Minion to complete: Test", messages[2].message
            assert_equal :info, messages[2].level
            assert_equal "model/method/wait", messages[2].metric
            assert_equal name, messages[2].name
          end
        end

        it ":on_exception_level" do
          minion = nil
          ParallelMinion::Minion.stub(:logger, logger) do
            minion = ParallelMinion::Minion.new(
              description:        "Test",
              on_exception_level: :error,
              metric:             "class/method"
            ) do |_h|
              sleep 1
              raise "Oh No"
            end
            # Wait for thread to complete
            assert_raises RuntimeError do
              minion.result
            end
          end

          messages = minion.logger.events
          name     = enabled ? "Minion" : "Inline"
          count    = enabled ? 3 : 2

          assert_equal count, messages.count, messages
          assert_equal "Started Test", messages[0].message
          assert_equal :info, messages[0].level
          assert_equal name, messages[0].name

          assert_equal "Completed Test -- Exception: RuntimeError: Oh No", messages[1].message
          assert_equal :error, messages[1].level
          refute_empty messages[1].backtrace
          assert_equal "class/method", messages[1].metric
          assert_equal name, messages[1].name

          if enabled
            assert_equal "Waited for Minion to complete: Test", messages[2].message
            assert_equal :info, messages[2].level
            assert_equal "class/method/wait", messages[2].metric
            assert_equal name, messages[2].name
          end
        end

        it "handle multiple minions concurrently" do
          # Start 10 minions
          minions = Array.new(10) do |i|
            # Each Minion returns its index in the collection
            ParallelMinion::Minion.new(i, description: "Minion:#{i}") { |counter| counter }
          end

          assert_equal 10, minions.count
          # Fetch the result from each Minion
          minions.each_with_index do |minion, index|
            assert_equal index, minion.result
          end
        end

        it "timeout" do
          if enabled
            minion = ParallelMinion::Minion.new(description: "Test", timeout: 100) { sleep 1 }

            assert_nil minion.result
            assert_predicate minion, :timed_out?
          end
        end

        it "distinguish a nil result from a timeout" do
          minion = ParallelMinion::Minion.new(description: "Test", timeout: 1000) { nil }

          assert_nil minion.result
          refute_predicate minion, :timed_out?
        end

        it "clear timed_out? once the minion completes" do
          if enabled
            minion = ParallelMinion::Minion.new(description: "Test", timeout: 100) do
              sleep 0.5
              42
            end

            assert_nil minion.result
            assert_predicate minion, :timed_out?

            sleep 0.01 while minion.working?

            assert_equal 42, minion.result
            refute_predicate minion, :timed_out?
          end
        end

        it "timeout and terminate thread with Exception" do
          if enabled
            minion = ParallelMinion::Minion.new(description: "Test", timeout: 100, on_timeout: Timeout::Error) { sleep 1 }

            assert_nil minion.result
            assert_predicate minion, :timed_out?
            # Give time for thread to terminate
            sleep 0.1

            assert_instance_of Timeout::Error, minion.exception
            refute_predicate minion, :working?
            assert_predicate minion, :completed?
            assert_predicate minion, :failed?
            assert_equal 0, minion.time_left
            # The ensure that returns database connections to the pool must have run to
            # completion despite the asynchronous Thread#raise that terminated the minion
            refute_nil minion.duration
          end
        end

        it "not report completed while the minion is still running" do
          if enabled
            minion = ParallelMinion::Minion.new(description: "Test") do
              sleep 0.5
              42
            end

            # Let the minion reach its sleep so that it is blocked, not merely runnable.
            # A blocked thread is still working, it has not completed.
            sleep 0.1

            refute_predicate minion, :completed?
            assert_predicate minion, :working?

            assert_equal 42, minion.result

            assert_predicate minion, :completed?
            refute_predicate minion, :working?
          end
        end

        it "raise exception when the minion terminated before #result was called" do
          minion = ParallelMinion::Minion.new(description: "Test") { raise "An exception" }
          # Force #result down the already-completed path, which must still join the thread
          # to pick up the exception rather than read it unsynchronized.
          sleep 0.01 while minion.working?

          assert_raises RuntimeError do
            minion.result
          end
        end

        it "record a failure during cleanup rather than losing it" do
          if enabled
            minion = ParallelMinion::Minion.new(description: "Test") { 42 }

            assert_equal 42, minion.result

            # Stand in for an interrupt delivered inside cleanup, which is masked until the
            # cleanup completes and then surfaces out of the same rescue.
            minion.stub(:start_time, "not a time") do
              minion.send(:cleanup)
            end

            assert_instance_of TypeError, minion.exception
          end
        end

        describe "application context" do
          # Stands in for any library holding its scoping context in thread local state,
          # such as ActsAsTenant.current_tenant or a Rails Current attribute.
          def register_tenant_context
            ParallelMinion::Minion.register_context(
              capture: -> { Thread.current[:tenant] },
              around:  lambda { |tenant, &block|
                previous                = Thread.current[:tenant]
                Thread.current[:tenant] = tenant
                begin
                  block.call
                ensure
                  Thread.current[:tenant] = previous
                end
              }
            )
          end

          it "carry thread local context into the minion" do
            register_tenant_context
            Thread.current[:tenant] = "acme"

            minion = ParallelMinion::Minion.new(description: "Test") { Thread.current[:tenant] }

            assert_equal "acme", minion.result
          end

          it "leave the calling thread untouched" do
            register_tenant_context
            Thread.current[:tenant] = "acme"

            ParallelMinion::Minion.new(description: "Test") { Thread.current[:tenant] }.result

            assert_equal "acme", Thread.current[:tenant]
          end

          it "capture in the calling thread, not in the minion" do
            register_tenant_context
            Thread.current[:tenant] = "acme"

            minion = ParallelMinion::Minion.new(description: "Test") { Thread.current[:tenant] }
            # Changing the value after the minion was created must not affect it
            Thread.current[:tenant] = "changed"

            assert_equal "acme", minion.result
          end

          it "nest handlers with the first registered outermost" do
            order = Queue.new
            2.times do |i|
              ParallelMinion::Minion.register_context(
                capture: -> { i },
                around:  lambda { |index, &block|
                  order << "before#{index}"
                  block.call
                  order << "after#{index}"
                }
              )
            end

            ParallelMinion::Minion.new(description: "Test") { order << "task" }.result

            assert_equal %w[before0 before1 task after1 after0], Array.new(order.size) { order.pop }
          end

          it "raise when a handler does not yield" do
            ParallelMinion::Minion.register_context(capture: -> {}, around: ->(_value, &_block) {})

            minion = ParallelMinion::Minion.new(description: "Test") { 42 }

            error = assert_raises RuntimeError do
              minion.result
            end

            assert_match(/context handler did not yield/, error.message)
          end

          it "raise from the initializer when capture fails" do
            ParallelMinion::Minion.register_context(
              capture: -> { raise "Broken handler" },
              around:  ->(_value, &block) { block.call }
            )

            error = assert_raises RuntimeError do
              ParallelMinion::Minion.new(description: "Test") { 42 }
            end

            assert_equal "Broken handler", error.message
          end
        end

        it "make description instance variable available" do
          minion = ParallelMinion::Minion.new(description: "Test") do
            description
          end

          assert_equal "Test", minion.result
        end

        it "make timeout instance variable available" do
          minion = ParallelMinion::Minion.new(description: "Test", timeout: 1000) do
            timeout
          end

          assert_equal 1000, minion.result
        end

        it "make enabled? method available" do
          minion = ParallelMinion::Minion.new(description: "Test") do
            enabled?
          end

          assert_equal enabled, minion.result
        end

        it "keep the original arguments" do
          minion = ParallelMinion::Minion.new(1, "data", 14.1, description: "Test") do |num, _str, float|
            num + float
          end

          assert_in_delta(15.1, minion.result)
          assert_equal [1, "data", 14.1], minion.arguments
        end
      end
    end
  end
end
