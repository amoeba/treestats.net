# frozen_string_literal: true

source 'https://rubygems.org'
ruby file: ".ruby-version"

gem 'json'
gem 'oj'
gem 'puma'
gem 'puma_worker_killer'
gem 'rack'
gem "ostruct", "~> 0.6.1"
gem 'rake'
gem 'sinatra'
gem 'sinatra-cross_origin'
gem 'sinatra-redis'

gem 'bcrypt'
gem 'mongoid'
gem 'redis'

gem 'clockwork'
gem 'resque'

gem 'sidekiq'
gem 'sidekiq-cron'

gem 'haml'
gem 'redcarpet', '~> 3.6'
gem 'sanitize', '~> 7.0'

group :development do
  gem 'nokogiri'
  gem 'pry'
  gem 'standardrb'
  gem 'foreman'
end

group :production do
  gem 'sentry-resque'
  gem 'sentry-sidekiq'
end

# The Sentry specs need this too. Everything that uses it requires it explicitly.
gem 'sentry-ruby', groups: [:production, :test], require: false

# Monitoring. lib/observability.rb requires these explicitly, in the web process only.
group :production, :test do
  gem 'opentelemetry-exporter-otlp', require: false
  gem 'opentelemetry-instrumentation-net_http', require: false
  gem 'opentelemetry-instrumentation-rack', require: false
  gem 'opentelemetry-instrumentation-redis', require: false
  gem 'opentelemetry-instrumentation-sinatra', require: false
  gem 'opentelemetry-sdk', require: false
  gem 'prometheus_exporter', require: false
end

group :test do
  gem 'minitest'
  gem 'rack-test'
end
