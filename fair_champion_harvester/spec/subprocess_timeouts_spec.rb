# frozen_string_literal: true

require "socket"
require "tmpdir"

# Every external step the harvester runs must have a time limit: one that can
# hang pins a Puma thread (and leaks a child process) on the test server, and a
# handful of them wedge the whole server until it is restarted (the 2026-08
# extruct outage; the Distiller and Tika had no limit until 0.1.20).
RSpec.describe "Subprocess time limits" do
  let(:meta) { FAIRChampionHarvester::MetadataObject.new }

  def exited(code)
    instance_double(Process::Status, exitstatus: code, success?: code.zero?)
  end

  describe FAIRChampionHarvester::Distiller do
    it "runs the rdf command under `timeout`, as argv (no shell), and cleans up its temp file" do
      seen = nil
      allow(Open3).to receive(:capture3) do |*args|
        seen = args
        [+"", +"", exited(0)]
      end
      described_class.do_distiller(meta, "<html><body>argv #{rand}</body></html>")

      env, *argv = seen
      expect(env).to eq("LANG" => "en_US.UTF-8")
      expect(argv.first(4)).to eq(["timeout", "-k", "5", described_class::TIMEOUT_SECONDS.to_s])
      expect(argv).to include("serialize", "--input-format", "rdfa", "--output-format", "jsonld")
      expect(File.exist?(argv.last)).to be(false)
    end

    it "reports a timeout and does not try to parse anything" do
      allow(Open3).to receive(:capture3).and_return([+"", +"", exited(124)])
      expect(FAIRChampionHarvester::Core).not_to receive(:parse_rdf)
      described_class.do_distiller(meta, "<html><body>timeout #{rand}</body></html>")
      expect(meta.comments.join).to include("The Distiller timed out after")
    end

    it "really kills a Distiller that hangs" do
      Dir.mktmpdir do |dir|
        sleeper = File.join(dir, "rdf")
        File.write(sleeper, "#!/bin/sh\nsleep 30\n")
        File.chmod(0o755, sleeper)
        stub_const("FAIRChampionHarvester::Utils::RDFCommand", sleeper)
        stub_const("FAIRChampionHarvester::Distiller::TIMEOUT_SECONDS", 1)

        started = Time.now
        described_class.do_distiller(meta, "<html><body>hang #{rand}</body></html>")
        expect(Time.now - started).to be < 10
        expect(meta.comments.join).to include("timed out after 1s")
      end
    end
  end

  describe FAIRChampionHarvester::Tika do
    it "limits the whole curl call with --max-time, not only the connection" do
      seen = nil
      allow(Open3).to receive(:capture3) do |*args|
        seen = args
        [+"", +"", exited(0)]
      end
      allow(described_class).to receive(:parse_tika_output)
      described_class.do_tika(meta, "argv body #{rand}")

      expect(seen).to include("--max-time", described_class::TIMEOUT_SECONDS.to_s)
      expect(seen).to include("--connect-timeout", "10")
    end

    it "really gives up on a Tika service that accepts the connection but never answers" do
      server = TCPServer.new("127.0.0.1", 0)
      held = []
      acceptor = Thread.new { loop { held << server.accept } }
      stub_const("FAIRChampionHarvester::Utils::TikaCommand", "http://127.0.0.1:#{server.addr[1]}/meta")
      stub_const("FAIRChampionHarvester::Tika::TIMEOUT_SECONDS", 1)

      started = Time.now
      described_class.do_tika(meta, "silent body #{rand}")
      expect(Time.now - started).to be < 10
      expect(meta.comments.join).to include("Apache Tika did not answer within 1s")
    ensure
      acceptor&.kill
      held&.each(&:close)
      server&.close
    end
  end
end
