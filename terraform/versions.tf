terraform {
  required_version = ">= 1.6"

  required_providers {
    oci = {
      source  = "oracle/oci"
      version = ">= 6.0"
    }
  }

  # Local state by default. To keep state in OCI Object Storage instead,
  # copy backend.tf.example to backend.tf and run `terraform init -migrate-state`.
}

provider "oci" {
  # Reads tenancy, user, fingerprint and key from ~/.oci/config.
  config_file_profile = var.oci_profile
  region              = var.region
}
