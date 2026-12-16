provider "google" {
  project = var.project_id
  region  = var.region
}

locals {
  cluster_name = "gke-${var.student_id}"

  # Compte de service des noeuds, cree une fois par le formateur (etape 0).
  node_service_account = "gke-nodes-infal105@${var.project_id}.iam.gserviceaccount.com"

  # Plan d'adressage : chaque etudiant a des plages calculees depuis son index.
  #   noeuds   : 10.0.<index>.0/24
  #   services : 10.1.<index>.0/24
  #   pods     : 10.<100+index>.0.0/17
  nodes_cidr    = "10.0.${var.student_index}.0/24"
  services_cidr = "10.1.${var.student_index}.0/24"
  pods_cidr     = "10.${100 + var.student_index}.0.0/17"

  labels = {
    tp    = "infal105"
    owner = var.student_id
  }
}

# VPC commun, cree par le formateur : on le lit, on ne le gere pas.
data "google_compute_network" "shared" {
  name = var.network_name
}

# Sous-reseau dedie a l'etudiant, avec les plages secondaires pods/services
# necessaires a un cluster VPC-native.
resource "google_compute_subnetwork" "student" {
  name                     = "snet-${var.student_id}"
  region                   = var.region
  network                  = data.google_compute_network.shared.self_link
  ip_cidr_range            = local.nodes_cidr
  private_ip_google_access = true

  secondary_ip_range {
    range_name    = "pods"
    ip_cidr_range = local.pods_cidr
  }

  secondary_ip_range {
    range_name    = "services"
    ip_cidr_range = local.services_cidr
  }
}

# Cluster GKE Autopilot : Google gere les noeuds, on ne paie que les pods.
resource "google_container_cluster" "autopilot" {
  name     = local.cluster_name
  location = var.region

  enable_autopilot    = true
  deletion_protection = false

  network    = data.google_compute_network.shared.self_link
  subnetwork = google_compute_subnetwork.student.self_link

  ip_allocation_policy {
    cluster_secondary_range_name  = "pods"
    services_secondary_range_name = "services"
  }

  # Noeuds sans IP publique (sortie Internet via le Cloud NAT commun),
  # API Kubernetes accessible depuis Internet pour kubectl.
  private_cluster_config {
    enable_private_nodes    = true
    enable_private_endpoint = false
  }

  release_channel {
    channel = var.release_channel
  }

  cluster_autoscaling {
    auto_provisioning_defaults {
      service_account = local.node_service_account
      oauth_scopes    = ["https://www.googleapis.com/auth/cloud-platform"]
    }
  }

  resource_labels = local.labels
}
