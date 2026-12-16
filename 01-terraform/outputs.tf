output "cluster_name" {
  value = google_container_cluster.autopilot.name
}

output "cluster_region" {
  value = google_container_cluster.autopilot.location
}

output "subnet_ranges" {
  value = {
    nodes    = local.nodes_cidr
    pods     = local.pods_cidr
    services = local.services_cidr
  }
}

output "get_credentials_command" {
  description = "Commande pour configurer kubectl sur ce cluster."
  value       = "gcloud container clusters get-credentials ${google_container_cluster.autopilot.name} --region ${var.region} --project ${var.project_id}"
}
