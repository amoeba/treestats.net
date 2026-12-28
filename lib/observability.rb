# frozen_string_literal: true

require "opentelemetry/sdk"
require "opentelemetry/exporter/otlp"
require "opentelemetry-instrumentation-net_http"
require "opentelemetry-instrumentation-rack"
require "opentelemetry-instrumentation-redis"
require "opentelemetry-instrumentation-sinatra"
require "prometheus_exporter"
require "prometheus_exporter/client"
require "prometheus_exporter/instrumentation"
require "prometheus_exporter/middleware"

# Sends traces to OTEL_EXPORTER_OTLP_ENDPOINT and request metrics to the
# prometheus_exporter process at PROMETHEUS_EXPORTER_HOST.
module Observability
  SERVICE_NAME = "treestats-production"

  # Labels requests by route pattern. Raw paths would create a new time series
  # for every character name.
  class RequestMetrics < PrometheusExporter::Middleware
    def default_labels(env, _result)
      {controller: "sinatra", action: env["sinatra.route"] || "unmatched"}
    end
  end

  def self.start_process_metrics
    PrometheusExporter::Instrumentation::Process.start(type: "web")
  end

  # The Mongo driver traces itself when this is set. It leaves query text out.
  ENV["OTEL_RUBY_INSTRUMENTATION_MONGODB_ENABLED"] ||= "true"

  OpenTelemetry::SDK.configure do |c|
    c.service_name = SERVICE_NAME
    c.use_all
  end
end
