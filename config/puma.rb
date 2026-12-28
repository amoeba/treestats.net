workers Integer(ENV['WEB_CONCURRENCY'] || 2)
threads_count = Integer(ENV['MAX_THREADS'] || 5)
threads threads_count, threads_count

preload_app!

port        ENV['PORT']     || 3000
environment ENV['RACK_ENV'] || 'development'

# Threads do not survive forking, so each worker starts its own process metrics.
before_worker_boot do
  Observability.start_process_metrics if defined?(Observability)
end
