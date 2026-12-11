module FAIRChampionHarvester
  class Distiller
    # Hard ceiling, in seconds, on the external `rdf` (Kellogg's Distiller)
    # process: the same protection extruct has had since 0.1.16. RDFa parsing
    # of a very large or pathological page could otherwise block the calling
    # (Puma) thread, and leak the child process, indefinitely; enough such
    # requests and every server slot is stuck until a restart. Configurable via
    # DISTILLER_TIMEOUT_SECONDS.
    TIMEOUT_SECONDS = ENV.fetch("DISTILLER_TIMEOUT_SECONDS", 30).to_i

    @@distillerknown = {}
    def self.do_distiller(meta, body)
      bhash = Digest::SHA256.hexdigest(body)
      if @@distillerknown[bhash]
        meta.comments << "INFO: Cached data is already parsed.  Returning\n"
        return
      end
      @@distillerknown[bhash] = true

      meta.comments << "INFO: Using 'Kellog's Distiller' to try to extract metadata from return value (message body).\n"
      #         $stderr.puts "BODY: \n\n #{body}"

      file = Tempfile.new("foo", encoding: "UTF-8")
      body = body.force_encoding("UTF-8")
      body.scrub!
      body = body.gsub(%r{"@context"\s*:\s*"https?://schema.org/?"}, '"@context": "https://schema.org/docs/jsonldcontext.json"')
      file.write(body)
      file.rewind
      meta.comments << "INFO: The message body is being examined by Distiller\n"
      # argv, not one shell string (as for extruct), with the `timeout`
      # coreutil in front so a hung parse is killed (-k 5: SIGKILL 5s after
      # the initial SIGTERM if it is ignored) instead of blocking this thread.
      command = [*Shellwords.split(FAIRChampionHarvester::Utils::RDFCommand),
                 "serialize", "--input-format", "rdfa", "--output-format", "jsonld", file.path]
      warn "distiller command: #{command.join(" ")}"
      begin
        result, _stderr, status = Open3.capture3(
          { "LANG" => "en_US.UTF-8" }, "timeout", "-k", "5", TIMEOUT_SECONDS.to_s, *command
        )
      ensure
        file.close
        file.unlink
      end
      warn ""

      if [124, 137].include?(status&.exitstatus)
        meta.comments << "WARN: The Distiller timed out after #{TIMEOUT_SECONDS}s examining the message body — skipping.\n"
        return
      end

      result = result.force_encoding("UTF-8")
      # warn "DIST RESULT: #{result}"
      if result =~ /@context/i
        meta.comments << "INFO: The Distiller found parseable data.  Parsing as RDF\n"
        Core.parse_rdf(meta, result, "application/ld+json")
      else # failure returns nil
        meta.comments << "WARN: The Distiller tool failed to find parseable data in the body, perhaps due to incorrectly formatted HTML, or simply lack of embedded metadata.\n"
      end
    end
  end
end
