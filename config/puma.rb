# This configuration file will be evaluated by Puma. The top-level methods that
# are invoked here are part of Puma's configuration DSL. For more information
# about methods provided by the DSL, see https://puma.io/puma/Puma/DSL.html.
#
# Puma starts a configurable number of processes (workers) and each process
# serves each request in a thread from an internal thread pool.
#
# You can control the number of workers using ENV["WEB_CONCURRENCY"]. You
# should only set this value when you want to run 2 or more workers. The
# default is already 1. You can set it to `auto` to automatically start a worker
# for each available processor.
#
# The ideal number of threads per worker depends both on how much time the
# application spends waiting for IO operations and on how much you wish to
# prioritize throughput over latency.
#
# As a rule of thumb, increasing the number of threads will increase how much
# traffic a given process can handle (throughput), but due to CRuby's
# Global VM Lock (GVL) it has diminishing returns and will degrade the
# response time (latency) of the application.
#
# The default is set to 3 threads as it's deemed a decent compromise between
# throughput and latency for the average Rails application.
#
# Any libraries that use a connection pool or another resource pool should
# be configured to provide at least as many connections as the number of
# threads. This includes Active Record's `pool` parameter in `database.yml`.
#
# Battletown defaults to 5, not Rails's 3: most of a request here is waiting (the database through PgBouncer, Hackatime on a dashboard with no
# project yet, Hack Club Auth for the checkout addresses, R2 for a picture nobody has asked this process for yet), and the health check /up
# needs a free thread too. With 3, a few slow calls left no thread for /up and the platform restarted a busy container. Each Active Record pool
# is sized from this in config/database.yml.
threads_count = ENV.fetch("RAILS_MAX_THREADS", 5)
threads threads_count, threads_count

# Specifies the `port` that Puma will listen on to receive requests; default is 3000.
port ENV.fetch("PORT", 3000)

# Allow puma to be restarted by `bin/rails restart` command.
plugin :tmp_restart

# Run the Solid Queue supervisor next to Puma (forked from it) for single-server deployments: set SOLID_QUEUE_IN_PUMA=1. It runs the scheduled rake tasks in
# config/recurring.yml through ScheduledTaskJob (config/queue.yml has the worker pools; the tables are in the primary database, db/migrate). Leave it unset and
# nothing changes: the tasks then run only from Orchard cron jobs. Do both at once and each task runs twice, so pause one side when switching.
plugin :solid_queue if ENV["SOLID_QUEUE_IN_PUMA"]

# Specify the PID file. Defaults to tmp/pids/server.pid in development.
# In other environments, only set the PID file if requested.
pidfile ENV["PIDFILE"] if ENV["PIDFILE"]
