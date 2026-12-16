variable "project_id" {
  description = "ID du projet GCP partage par toute la promotion."
  type        = string
  default     = "labs-infal105-2026"
}

variable "region" {
  description = "Region GCP du TP."
  type        = string
  default     = "europe-west9"
}

variable "student_id" {
  description = "Identifiant unique de l'etudiant (fourni par le formateur). Sert de prefixe a toutes ses ressources."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9]{2,14}$", var.student_id))
    error_message = "student_id : 3 a 15 caracteres, minuscules et chiffres uniquement, commence par une lettre."
  }
}

variable "student_index" {
  description = "Numero de l'etudiant (1 a 20, fourni par le formateur). Sert a calculer des plages IP qui ne se chevauchent pas."
  type        = number

  validation {
    condition     = var.student_index >= 1 && var.student_index <= 20 && floor(var.student_index) == var.student_index
    error_message = "student_index doit etre un entier entre 1 et 20."
  }
}

variable "network_name" {
  description = "Nom du VPC commun cree par le formateur."
  type        = string
  default     = "vpc-infal105"
}

variable "release_channel" {
  description = "Canal de mise a jour GKE."
  type        = string
  default     = "REGULAR"
}
