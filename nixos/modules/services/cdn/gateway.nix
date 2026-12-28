{ api, ca }:
''
  ssl_client_certificate ${ca};
  ssl_verify_client on;
  access_log off;
  client_max_body_size 64k;
  location ~ ^/etcdserverpb\.(KV/Range|Watch/Watch)$ {
    grpc_pass grpc://${api};
    grpc_read_timeout 24h;
    grpc_send_timeout 24h;
  }
  location / { return 403; }
''
