
terraform {
  required_version = ">= 1.5.0"
  required_providers {
    oci = {
      source  = "oracle/oci"
      version = ">= 6.0.0"
    }
    tls = {
      source  = "hashicorp/tls"
      version = ">= 4.0.0"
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

locals {
  compartments = {
    "cmp-infra"      = "Infrastructure general compartment"
    "cmp-dmzpublic"  = "Public DMZ compartment"
    "cmp-dmzprivate" = "Private DMZ compartment"
    "cmp-internal"   = "Internal workloads compartment"
    "cmp-network"    = "Infrastructure network component compartment"
  }
}

variable "vcn_id_claude" {
  description = "VCN id for the infra used by claude"
  type        = string
  default     = "ocid1.vcn.oc1.ap-sydney-1.amaaaaaad6sphmqa5i2ihxjl6wyhomusaeapzayzvtz5awlznmmt7jx7jpbq"
}

variable "vcn_name" {
  description = "VCN display name"
  type        = string
  default     = "vcn-delasoft"
}

variable "vcn_cidrs" {
  description = "CIDR blocks for the VCN"
  type        = list(string)
  default     = [
      "10.100.0.0/16"
     ,"10.101.0.0/16"
     ,"10.102.0.0/16"
  ]
}

variable "subnet_cidrs" {
  description = "Lookup dictionary mapping subnet names to their allocated CIDR blocks"
  type        = map(string)
  default = {
    "sn-dmzpublic-edgeweb"     = "10.100.0.0/24"
    "sn-dmzprivate-webservice" = "10.101.0.0/24"
    "sn-internal-apigateway"   = "10.102.0.0/24"
    "sn-internal-apifunction"  = "10.102.1.0/24"
    "sn-internal-database"     = "10.102.2.0/24"
  }
}

data "oci_identity_availability_domains" "this" {
  compartment_id = var.tenancy_ocid
}

# Fetch all OCI regional services (Object Storage, Vault, etc.) for the Service Gateway
data "oci_core_services" "all_oci_services" {
  filter {
    name   = "name"
    values = ["All .* Services In Oracle Services Network"]
    regex  = true
  }
}

