output "public_ip" {
  value = oci_core_public_ip.app.ip_address
}

output "site_url" {
  value = var.domain != "" ? "https://${var.domain}" : "https://${replace(oci_core_public_ip.app.ip_address, ".", "-")}.sslip.io"
}

output "admin_ssh" {
  value = "ssh ubuntu@${oci_core_public_ip.app.ip_address}"
}

output "github_secrets" {
  description = "Values to put in the app repo's GitHub secrets"
  value = {
    DEPLOY_HOST = oci_core_public_ip.app.ip_address
    DEPLOY_USER = "deploy"
  }
}

output "image_used" {
  value = data.oci_core_images.ubuntu.images[0].display_name
}
