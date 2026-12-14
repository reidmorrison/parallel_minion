source "https://rubygems.org"

gemspec

gem "amazing_print"
gem "appraisal"
# Runs minions inside a Fiber scheduler, as Falcon does, in test/minion_fiber_scheduler_test.rb.
# CRuby only, like Falcon itself: its io-event dependency does not build on JRuby.
gem "async", platform: :ruby
gem "rake"
gem "rubocop"
gem "rubocop-minitest"
gem "rubocop-rake"
gem "simplecov", require: false
gem "solargraph"
# Autoloads in test/minion_executor_test.rb, as Rails does
gem "zeitwerk"

# Rails 7.2 stack: MRI needs explicit base64/bigdecimal on Ruby 3.4+ (stdlib default gems).
gem "activerecord", "~> 7.2"
gem "base64"
gem "bigdecimal"
gem "minitest", ">= 5.1", "< 6"
# Boots a real Rails application in test/railtie_test.rb, in a child process
gem "railties", "~> 7.2"
gem "sqlite3", ">= 1.4", platform: :ruby
