# Semantic Logger v5, from 5.3, and v6 are both supported. Rails 7.2, and so JRuby, runs v5,
# Rails 8.1 runs v6, and Rails 8.0 the latest release.
appraise "rails_7.2" do
  gem "activerecord", "~> 7.2"
  gem "railties", "~> 7.2"
  gem "semantic_logger", "~> 5.3"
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
  gem "semantic_logger", ">= 6.0.0.beta1", "< 7"
end
