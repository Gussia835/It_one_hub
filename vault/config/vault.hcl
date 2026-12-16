ui = true
disable_mlock = true

storage "file" {
  # /vault/file — внутреннее хранилище образа hashicorp/vault (named volume vault_data).
  # Не используем /vault/data: этот путь в образе занят, Vault упадёт с "permission denied".
  path = "/vault/file"
}

listener "tcp" {
  address     = "0.0.0.0:8200"
  tls_disable = true
}

api_addr = "http://vault:8200"
