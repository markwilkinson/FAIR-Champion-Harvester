module FAIRChampionHarvester
  class Tika
    # Hard ceiling, in seconds, on the whole call to the Tika service.
    # --connect-timeout only bounds connecting: without --max-time, a Tika
    # service that stalls on a file (large or malformed documents) keeps curl,
    # and the calling Puma thread, waiting forever. Configurable via
    # TIKA_TIMEOUT_SECONDS.
    TIMEOUT_SECONDS = ENV.fetch("TIKA_TIMEOUT_SECONDS", 60).to_i
    CURL_TIMED_OUT = 28 # curl's exit status when --max-time is exceeded

    @seen_digests = Set.new

    def self.do_tika(meta, body)
      digest = Digest::SHA256.hexdigest(body.to_s)
      if @seen_digests.include?(digest)
        meta.comments << "INFO: Tika skipping body — identical content already parsed.\n"
        return
      end
      @seen_digests << digest

      file = Tempfile.new("foo")
      file.binmode
      file.write(body)
      file.rewind
      meta.comments << "INFO: The message body is being examined by Apache Tika\n"

      stdout, stderr, status = Open3.capture3(
        "curl", "--silent", "--show-error", "--connect-timeout", "10",
        "--max-time", TIMEOUT_SECONDS.to_s,
        "-T", file.path,
        "--header", "Accept: application/rdf+xml",
        FAIRChampionHarvester::Utils::TikaCommand
      )
      file.close
      file.unlink # deletes the temp file

      if status.exitstatus == CURL_TIMED_OUT
        meta.comments << "WARN: Apache Tika did not answer within #{TIMEOUT_SECONDS}s — skipping.\n"
        return
      end
      unless status.success?
        meta.comments << "WARN: Tika curl call failed (exit #{status.exitstatus}): #{stderr.strip}\n"
        return
      end

      meta.comments << "INFO: The response from Apache Tika is being parsed\n"
      FAIRChampionHarvester::Tika.parse_tika_output(meta, stdout)
    end

    def self.parse_tika_output(meta, output)
      # $stderr.puts "\n\n\n\n\nTIKA OUTPUT\n\nX#{output}X\n\n\n\n\n"
      # annoyingly, when you ask Tika for rdfxml, it gives it to you INSIDE an XML element
      # meaning that you cannot directly parse it as RDF.   Grrrrrrr....
      meta.comments << "INFO:  entering Tika parser - sample of input #{output[0..50]}.\n"

      unless output[0] == "<" # check if it is XML
        meta.comments << "CRITICAL:  Tika parser expected XML. Aborting. \n"
        return
      end

      xml = Nokogiri::XML(output)
      rdf = xml.xpath("//rdf:RDF", "rdf" => "http://www.w3.org/1999/02/22-rdf-syntax-ns#")
      rdf_string = rdf.to_xml

      r = RDF::Format.for(content_type: "application/rdf+xml").reader.new(rdf_string)
      g = RDF::Graph.new << r
      meta.merge_rdf(g.statements)
      meta.comments << "INFO: Tika executed successfully (this doesn't necessarily mean that it discovered any metadata...)\n"
    end
  end
end
