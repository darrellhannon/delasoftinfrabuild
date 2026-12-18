
terraform {
  required_providers {
    oci = {
      source = "oracle/oci"
    }
  }
}

# Automatically populated by OCI Resource Manager at runtime
variable "tenancy_ocid" {
  type = string
}
variable "region" {
  type = string
}

# Resource Manager automatically authenticates via Resource Principal
provider "oci" {
  region = var.region
}

