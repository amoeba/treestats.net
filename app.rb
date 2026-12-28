# Initialize Sentry as soon as possible as recommended
if ENV['RACK_ENV'] == 'production'
  require 'sentry-ruby'
  require 'sentry-resque'
  require_relative 'lib/sentry_upload_filter'

  Sentry.init do |config|
    config.dsn = ENV['SENTRY_DSN']
    config.traces_sample_rate = 0.01
    config.before_send = SentryUploadFilter.method(:filter)
    config.before_send_transaction = SentryUploadFilter.method(:filter)

    if ENV['GIT_REV']
      config.release = ENV['GIT_REV']
    end
  end
end

# Regular app startup begins now
require 'bundler/setup'
Bundler.require(:default)
require_relative 'lib/upload_sampling'

require 'sinatra/redis'
require 'sinatra/cross_origin'

# Tracing and metrics, for the web process on Dokku only. This must load after the
# libraries it instruments and before the app class is defined.
if ENV['RACK_ENV'] == 'production' && ENV['DYNO'].to_s.start_with?('web.')
  require_relative 'lib/observability'
end

PumaWorkerKiller.enable_rolling_restart if ENV['RACK_ENV'] == 'production'

%w[models routes helpers].each do |d|
  Dir["./#{d}/*.rb"].each { |file| require file }
end

%w[
  lib/clock.rb
  lib/data_poller_config.rb
  lib/graph_job.rb
  lib/query_cache_job.rb
  lib/rate_limiter.rb
  lib/stats_job.rb
].each { |file| require_relative file }

require_relative 'lib/asset_server'

class TreeStats < Sinatra::Base
  configure :production do
    use Sentry::Rack::CaptureExceptions
    raise "SESSION_SECRET must be set in production" unless ENV['SESSION_SECRET']
  end

  set :root, File.dirname(__FILE__)

  set :assets_prefix, '/assets'
  configure { set :asset_server, AssetServer.new(root) }

  # Explicitly register Sinatra::Redis so the method `redis` is available
  # to other parts of our application like routes
  register Sinatra::Redis

  # Routes (alpha order)
  register Sinatra::TreeStats::Routing::Accounts
  # News management routes must precede Admin's /admin/* catch-all.
  register Sinatra::TreeStats::Routing::News
  register Sinatra::TreeStats::Routing::Admin
  register Sinatra::TreeStats::Routing::Allegiances
  register Sinatra::TreeStats::Routing::Chain
  register Sinatra::TreeStats::Routing::General
  register Sinatra::TreeStats::Routing::PlayerCounts
  register Sinatra::TreeStats::Routing::Rankings
  register Sinatra::TreeStats::Routing::Search
  register Sinatra::TreeStats::Routing::Stats
  register Sinatra::TreeStats::Routing::Titles
  register Sinatra::TreeStats::Routing::Upload
  register Sinatra::TreeStats::Routing::Dashboards

  # CORS
  register Sinatra::CrossOrigin

  # Load server route last because it has catch-alls
  register Sinatra::TreeStats::Routing::Server

  configure do
    # Turn on logging
    enable :logging

    set :protection, false
    set :host_authorization, {}

    # Sessions (used by the admin login flow). The session cookie is signed
    # with SESSION_SECRET; CSRF/timing checks live in AdminHelper.
    set :session_secret, ENV.fetch(
      'SESSION_SECRET',
      'dev-only-secret-change-in-production-' + ('x' * 64)
    )
    set :sessions, same_site: :lax, httponly: true, secure: (ENV['RACK_ENV'] == 'production')

    # Mongoid
    Mongoid.load!('./config/mongoid.yml')
    Mongo::Logger.logger.level = ::Logger::INFO

    # Redis
    redis_url = ENV['REDIS_URL'] || 'redis://localhost:6379'
    uri = URI.parse(redis_url)
    set :redis, redis_url

    # Resque
    Resque.redis = Redis.new(host: uri.host, port: uri.port, password: uri.password)

    # Pre-load the rate-limit Lua script so evalsha works on first call
    begin
      r = Redis.new(host: uri.host, port: uri.port, password: uri.password)
      RateLimiter.preload!(r)
    ensure
      r&.close
    end

    # CORS
    enable :cross_origin
  end

  helpers do
    include Sinatra::TreeStats::AssetHelper
    include RequestHelper
    include AdminHelper
    include NewsHelper
    include UploadHelper
  end

  not_found do
    haml :not_found
  end
end
