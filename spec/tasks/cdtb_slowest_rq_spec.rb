# frozen_string_literal: true

require "rspec"
require "rake"
require "tempfile"

RSpec.describe "rake cdtb:logs:slowest_rq" do
  let(:rake_application) { Rake::Application.new }
  let(:task) { rake_application["cdtb:logs:slowest_rq"] }
  let(:header) { "DURATION ms | STATUS | HTTP METHOD | REQUEST URL | REQUEST ID\n" }

  around do |example|
    previous_application= Rake.application
    Rake.application= rake_application
    load File.expand_path("../../lib/tasks/logs.rake", __dir__)
    example.run
  ensure
    Rake.application= previous_application
  end

  def started(id, url = "/#{id}", method = "GET")
    %(I, [2026-12-24T00:00:12.826821 #994564] INFO -- : [#{id}] Started #{method} "#{url}" for 127.0.0.1 at 2026-12-24 00:00:12 +0100\n)
  end

  def completed(id, duration, status = "200 OK")
    %(I, [2026-12-24T00:00:12.942005 #994564] INFO -- : [#{id}] Completed #{status} in #{duration}ms (Views: 1.0ms)\n)
  end

  def with_log(contents)
    Tempfile.create("cdtb-slowest-requests") do |file|
      file.write(contents)
      file.flush
      yield file.path
    end
  end

  it "orders all statuses by duration and includes ties at the limit" do
    log= started("a", "/a?locale=es") + started("b", "/b", "POST") + started("c") + started("d")
    log+= completed("a", 900) + completed("b", 1500, "404 Not Found") +
          completed("c", 900, "500 Internal Server Error") + completed("d", 300)

    with_log(log) do |path|
      expect { task.invoke(path, "2") }.to output(header +
        "1500ms | 404 | POST | /b | b\n" \
        "900ms | 200 | GET | /a?locale=es | a\n" \
        "900ms | 500 | GET | /c | c\n").to_stdout
    end
  end

  it "defaults to 20 results and keeps every tie at the cutoff" do
    log= (1..21).map { |i| started(i.to_s) + completed(i.to_s, i == 21 ? 1 : 2) }.join

    with_log(log) do |path|
      expected= (1..20).map { |i| "2ms | 200 | GET | /#{i} | #{i}\n" }.join
      expect { task.invoke(path) }.to output(header + expected).to_stdout
    end
  end

  it "returns more than the default limit when requests tie" do
    log= (1..21).map { |i| started(i.to_s) + completed(i.to_s, 100) }.join

    with_log(log) do |path|
      expected= (1..21).map { |i| "100ms | 200 | GET | /#{i} | #{i}\n" }.join
      expect { task.invoke(path) }.to output(header + expected).to_stdout
    end
  end

  it "discards old ties when a later request raises the cutoff" do
    log= started("a") + completed("a", "1.5") + started("b") + completed("b", "1.5") +
         started("c") + completed("c", "2.5") + started("d") + completed("d", "3.5")

    with_log(log) do |path|
      expect { task.invoke(path, "2") }.to output(header +
        "3.5ms | 200 | GET | /d | d\n" \
        "2.5ms | 200 | GET | /c | c\n").to_stdout
    end
  end

  it "compares durations precisely when deciding ties" do
    log= started("a") + completed("a", "1.0000000000000001") + started("b") + completed("b", "1")

    with_log(log) do |path|
      expect { task.invoke(path, "1") }.to output("#{header}1.0000000000000001ms | 200 | GET | /a | a\n").to_stdout
    end
  end

  it "uses the production log by default" do
    expect(File).to receive(:foreach).with("log/production.log")
                                     .and_yield(started("a"))
                                     .and_yield(completed("a", 100))
    expect { task.invoke }.to output("#{header}100ms | 200 | GET | /a | a\n").to_stdout
  end

  it "evicts the oldest pending request and removes completed requests from the FIFO" do
    log= (1..10).map { |i| started(i.to_s) }.join
    log+= completed("2", 100) + started("11") + started("12")
    log+= completed("1", 500) + completed("3", 400) + completed("11", 300) + completed("12", 200)

    with_log(log) do |path|
      expect { task.invoke(path, "5") }.to output(header +
        "500ms | 200 | UNKNOWN | UNKNOWN | 1\n" \
        "400ms | 200 | GET | /3 | 3\n" \
        "300ms | 200 | GET | /11 | 11\n" \
        "200ms | 200 | GET | /12 | 12\n" \
        "100ms | 200 | GET | /2 | 2\n").to_stdout
    end
  end

  it "keeps the duration and status when the Started line is missing" do
    with_log(completed("missing", 42, "404 Not Found")) do |path|
      expect { task.invoke(path) }.to output("#{header}42ms | 404 | UNKNOWN | UNKNOWN | missing\n").to_stdout
    end
  end

  it "prints the header when the log contains no completed requests" do
    with_log("") do |path|
      expect { task.invoke(path) }.to output(header).to_stdout
    end
  end

  it "rejects duplicate active request IDs rather than guessing their URLs" do
    with_log(started("same", "/first") + started("same", "/second")) do |path|
      expect { task.invoke(path) }.to raise_error(ArgumentError, "duplicate active request ID: same")
    end
  end

  it "rejects invalid limits" do
    with_log("") do |path|
      ["0", "-1", "1.5", "invalid"].each do |limit|
        task.reenable
        expect { task.invoke(path, limit) }.to raise_error(ArgumentError, "limit must be a positive integer")
      end
    end
  end
end
