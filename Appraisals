appraise "rails_7.2" do
  gem "activerecord", "~> 7.2"
  gem "railties", "~> 7.2"
  # ActiveRecord on JRuby needs AR-JDBC, which has no release for Rails 8 yet. So JRuby runs
  # the database tests against Rails 7.2 only.
  gem "activerecord-jdbcsqlite3-adapter", "~> 72.0", platform: :jruby
end

appraise "rails_8.0" do
  gem "activerecord", "~> 8.0.0"
  gem "railties", "~> 8.0.0"
end

appraise "rails_8.1" do
  gem "activerecord", "~> 8.1.1"
  gem "railties", "~> 8.1.1"
end
