terraform {
  required_version = ">= 1.6"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 8.0"
    }
  }

  # Backend partiel : bucket et prefix sont fournis a "terraform init"
  # (un prefix par etudiant => un etat Terraform isole par etudiant).
  backend "gcs" {}
}
