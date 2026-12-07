variable "oci_profile" {
  description = "Profile name in ~/.oci/config"
  type        = string
  default     = "DEFAULT"
}

variable "region" {
  description = "OCI region identifier, e.g. ap-mumbai-1, ap-singapore-1"
  type        = string
}

variable "compartment_ocid" {
  description = "Compartment to create everything in (the tenancy OCID works for the root compartment)"
  type        = string
}

variable "name" {
  description = "Prefix for every resource name"
  type        = string
  default     = "deploykit"
}

variable "availability_domain_index" {
  description = "Which availability domain to use (0, 1 or 2). Change it if you get 'Out of host capacity'."
  type        = number
  default     = 0
}

# --- Server size ---------------------------------------------------------
# VM.Standard.A1.Flex (ARM) stays inside Always Free up to 4 OCPU / 24 GB total,
# so it keeps running after the trial credits end.
# VM.Standard.E4.Flex / E5.Flex (x86) are paid from credits and are stopped when
# the trial ends unless you upgrade to Pay As You Go.
variable "shape" {
  type    = string
  default = "VM.Standard.A1.Flex"
}

variable "ocpus" {
  type    = number
  default = 2
}

variable "memory_gbs" {
  type    = number
  default = 12
}

variable "boot_volume_gbs" {
  description = "Always Free includes 200 GB of block storage in total"
  type        = number
  default     = 50
}

# --- Access ---------------------------------------------------------------
variable "admin_ssh_public_key" {
  description = "Your own public key, for the 'ubuntu' admin user"
  type        = string
}

variable "deploy_ssh_public_key" {
  description = "Public half of the key GitHub Actions uses. The 'deploy' user can only run the deploy script."
  type        = string
}

variable "ssh_allowed_cidr" {
  description = "Who may reach port 22. GitHub-hosted runners use changing IPs, so this is open by default; key-only auth is enforced."
  type        = string
  default     = "0.0.0.0/0"
}

# --- App ------------------------------------------------------------------
variable "domain" {
  description = "Domain pointing at the reserved IP. Leave empty to use <ip>.sslip.io."
  type        = string
  default     = ""
}

variable "acme_email" {
  description = "Email for Let's Encrypt expiry notices (optional)"
  type        = string
  default     = ""
}

variable "app_port" {
  description = "Port the app listens on inside its container"
  type        = number
  default     = 8080
}

variable "health_path" {
  description = "Path that returns 2xx when the app is healthy"
  type        = string
  default     = "/healthz"
}
