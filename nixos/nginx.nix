{ config, lib, pkgs, user, ...}:
lib.mkMerge [  
(lib.mkIf config.custom.nginx.enable {
  security.acme = {
    acceptTerms = true;
    defaults.email = "souonchouryuu@proton.me";
  };

  services.nginx = {
    enable = true;
    virtualHosts = {
      "192.168.1.101" = {
        listen = [
          { addr = "0.0.0.0"; port = 80;}
        ];
        locations = {
          "/" = {
            proxyPass = "http://127.0.0.1:3210";
          };
        };
      };

      "localhost" = {
        listen = [
          { addr = "0.0.0.0"; port = 80;}
        ];
        locations = {
          "/" = {
            proxyPass = "http://127.0.0.1:3210";
          };
        };
      };

      # "nextcloud.farmtasker.au" = {
      #   listen = [
      #     # { addr = "0.0.0.0"; port = 9999; }
      #     { addr = "0.0.0.0"; port = 80; }
      #   ];
      #   locations = {
      #     "/" = {
      #       proxyPass = "http://127.0.0.1";
      #     };
      #   };
      # };

      "local.farmtasker.au" = {
        enableACME = true;
        extraConfig = ''
          # real client IP forwarding
          proxy_set_header Host $host;
          proxy_set_header X-Real-IP $remote_addr;
          proxy_set_header X-Forwarded-For $remote_addr;
          proxy_set_header X-Forwarded-Proto $scheme;

          # upload tuning
          client_max_body_size 0;
          proxy_request_buffering off;
          proxy_http_version 1.1;
        '';
        forceSSL = true;
          sslCertificate = "/var/lib/acme/local.farmtasker.au/fullchain.pem";
          sslCertificateKey = "/var/lib/acme/local.farmtasker.au/key.pem";
          sslTrustedCertificate = "/var/lib/acme/local.farmtasker.au/chain.pem";
        listen = [
          { addr = "0.0.0.0"; port = 443; ssl = true;}
          { addr = "0.0.0.0"; port = 80;}
        ];
        locations = {
          "/" = {
            proxyPass = "http://127.0.0.1:3210";
          };
        };
      };

      "jellyfin.farmtasker.au" = {
        enableACME = true;
        extraConfig = ''
          # real client IP forwarding
          proxy_set_header Host $host;
          proxy_set_header X-Real-IP $remote_addr;
          proxy_set_header X-Forwarded-For $remote_addr;
          proxy_set_header X-Forwarded-Proto $scheme;

          # upload tuning
          client_max_body_size 0;
          proxy_request_buffering off;
          proxy_http_version 1.1;
        '';
        forceSSL = true;
          sslCertificate = "/var/lib/acme/jellyfin.farmtasker.au/fullchain.pem";
          sslCertificateKey = "/var/lib/acme/jellyfin.farmtasker.au/key.pem";
          sslTrustedCertificate = "/var/lib/acme/jellyfin.farmtasker.au/chain.pem";
        listen = [
          { addr = "0.0.0.0"; port = 443; ssl = true;}
          { addr = "0.0.0.0"; port = 80;}
        ];
        locations = {
          "/" = {
            proxyPass = "http://127.0.0.1:8096";
          };
        };
      };

    };
  };
  networking.firewall.allowedTCPPorts = [ 9999 80 443 3000 2222 11434 11435 21434 ];
  networking.firewall.allowedUDPPorts = [ 9999 80 443 3000 2222 11434 11435 21434 ];
})
(lib.mkIf (config.custom.sops.enable && config.custom.llm.enable) {
  sops.secrets.ollama_apikey = {
    owner = "nginx";
    group = "nginx";
    mode = "0440";
  };
  sops.secrets.ollama_bearer = {
    owner = "nginx";
    group = "nginx";
    mode = "0440";
  };
})
]
