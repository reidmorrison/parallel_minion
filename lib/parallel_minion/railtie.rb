module ParallelMinion # :nodoc:
  class Railtie < Rails::Railtie # :nodoc:
    #
    # Make the ParallelMinion config available in the Rails application config
    #
    # `config.parallel_minion` _is_ the ParallelMinion::Minion class, so every setting on the
    # class can be assigned through it.
    #
    # Example: Make debugging easier
    #    in file config/environments/development.rb
    #
    #   Rails.application.configure do
    #     # Run Minions in the current thread to make debugging easier
    #     config.parallel_minion.enabled = false
    #
    #     # Change the log level for the started log messages to :debug,
    #     # so that they do not show up in production when log level is :info.
    #     config.parallel_minion.started_log_level = :debug
    #
    #     # Change the log level for the completed log messages to :debug,
    #     # so that they do not show up in production when log level is :info.
    #     config.parallel_minion.completed_log_level = :debug
    #
    #     # Add a model so that its current scope is copied to the Minion
    #     config.after_initialize do
    #       # Perform in an after_initialize so that the model has been loaded
    #       config.parallel_minion.scoped_classes << MyScopedModel
    #     end
    #   end
    #
    # Example: Carry the current attributes into every Minion
    #    in file config/initializers/parallel_minion.rb
    #
    #   ParallelMinion::Minion.register_context(
    #     capture: -> { Current.attributes.dup },
    #     around:  ->(attributes, &block) { Current.set(**attributes, &block) }
    #   )
    config.parallel_minion = ::ParallelMinion::Minion

    # Run every Minion inside the application executor, so that the thread it runs in gets
    # the same reloading and ActiveRecord connection handling as the request cycle.
    #
    # Assigned here rather than at load time because the executor only exists once the
    # application has been built. Set `ParallelMinion::Minion.executor = nil` afterwards to
    # opt out.
    #
    # Not with `config.allow_concurrency = false`. Rails then holds a single lock for the whole
    # of every executor run, so that only one runs at a time, and a Minion's caller is already
    # inside one. A Minion could never enter the executor: it would wait for its caller, while
    # its caller waits for it in #result. Minions run outside the executor then, as they did
    # before 2.0.
    #
    # Rails reads that setting only once initialization is over, so it may also be made in
    # config/initializers or in an after_initialize hook, which run after this. So it is checked
    # again then, by a hook registered here, which runs after those from config/application.rb
    # and the environment files, but not after any registered from config/initializers. Minions
    # created before then still run inside the executor. Only the executor assigned here is
    # withdrawn: an application that set another keeps it. A `false` already made when this
    # runs is final, even if config/initializers sets it back: without more state, this could
    # not tell an executor it should assign then from an opt-out it must not undo.
    initializer "parallel_minion.executor" do |app|
      next if app.config.allow_concurrency == false

      ::ParallelMinion::Minion.executor = app.executor
      app.config.after_initialize do
        next unless app.config.allow_concurrency == false
        next unless ::ParallelMinion::Minion.executor.equal?(app.executor)

        ::ParallelMinion::Minion.executor = nil
      end
    end
  end
end
