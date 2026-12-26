# frozen_string_literal: true

module YamiMUD
  # TLS server context. Uses the configured certificate and key, or (when
  # `tls.self_signed` is true and none are configured) generates a
  # self-signed certificate once and stores it in the data directory.
  module TLS
    module_function

    def context(cert_file:, key_file:, min_version: "TLS1_2")
      cert = OpenSSL::X509::Certificate.new(File.read(cert_file))
      key = OpenSSL::PKey.read(File.read(key_file))
      extra = []
      # Additional certificates in the cert file form the chain.
      pems = File.read(cert_file).scan(/-----BEGIN CERTIFICATE-----.+?-----END CERTIFICATE-----/m)
      pems.drop(1).each { |pem| extra << OpenSSL::X509::Certificate.new(pem) }
      ctx = OpenSSL::SSL::SSLContext.new
      ctx.cert = cert
      ctx.key = key
      ctx.extra_chain_cert = extra unless extra.empty?
      ctx.min_version = OpenSSL::SSL.const_get("#{min_version}_VERSION")
      ctx.verify_mode = OpenSSL::SSL::VERIFY_NONE # clients are not asked for certificates
      ctx.freeze
      ctx
    rescue Errno::ENOENT, OpenSSL::OpenSSLError, NameError => e
      raise ConfigError, "TLS setup failed: #{e.message}"
    end

    # (1.0.25) The names a self-signed certificate is for: a domain name
    # goes in as DNS, an IP address (v4 or v6) as IP, as clients check them.
    # Several may be given, separated by commas or spaces.
    def subject_alt_names(hostname)
      names = hostname.to_s.split(/[\s,]+/).reject(&:empty?)
      names = ["localhost"] if names.empty?
      names.map do |n|
        IPAddr.new(n)
        "IP:#{n}"
      rescue IPAddr::Error
        "DNS:#{n}"
      end
    end

    # The names an existing certificate was made for, as subject_alt_names
    # gives them (nil when it can't be read).
    def names_in(cert_file)
      cert = OpenSSL::X509::Certificate.new(File.read(cert_file))
      ext = cert.extensions.find { |e| e.oid == "subjectAltName" } or return []
      canonical(ext.value.split(/,\s*/).map { |v| v.sub(/\AIP Address:/, "IP:").strip })
    rescue OpenSSL::OpenSSLError, SystemCallError
      nil
    end

    # names written one way only: IP addresses as IPAddr writes them, sorted
    def canonical(names)
      names.map { |n| n.start_with?("IP:") ? "IP:#{IPAddr.new(n[3..])}" : n }.sort
    rescue IPAddr::Error
      names.sort
    end

    def self_signed!(dir, hostname: "localhost")
      FileUtils.mkdir_p(dir)
      cert_file = File.join(dir, "self_signed.crt")
      key_file = File.join(dir, "self_signed.key")
      sans = subject_alt_names(hostname)
      have = File.file?(cert_file) && File.file?(key_file)
      # (1.0.25) a certificate made for other names (tls.hostname changed,
      # or made before IP addresses were recorded as such) is made again
      if have && names_in(cert_file) != canonical(sans)
        Log.info("the self-signed TLS certificate in #{dir} is for other names; making one for #{sans.join(', ')}")
        have = false
      end
      unless have
        key = OpenSSL::PKey::RSA.new(2048)
        name = OpenSSL::X509::Name.new([["CN", sans.first.sub(/\A(?:DNS|IP):/, ""), OpenSSL::ASN1::UTF8STRING]])
        cert = OpenSSL::X509::Certificate.new
        cert.version = 2
        cert.serial = SecureRandom.random_number(2**64)
        cert.subject = name
        cert.issuer = name
        cert.public_key = key.public_key
        cert.not_before = Time.now - 60
        cert.not_after = Time.now + (10 * 365 * 86_400)
        ef = OpenSSL::X509::ExtensionFactory.new(cert, cert)
        cert.add_extension(ef.create_extension("basicConstraints", "CA:FALSE", true))
        cert.add_extension(ef.create_extension("subjectAltName", sans.join(",")))
        cert.sign(key, OpenSSL::Digest.new("SHA256"))
        AtomicFile.write(key_file, key.to_pem)
        File.chmod(0o600, key_file)
        AtomicFile.write(cert_file, cert.to_pem)
        Log.warn("generated a self-signed TLS certificate in #{dir} for #{sans.join(', ')}; configure a real one for production")
      end
      [cert_file, key_file]
    end
  end
end
