terraform {
  required_providers {
    oci = {
      source = "oracle/oci"
    }
  }
}

# Resource Manager automatically authenticates via Resource Principal
provider "oci" {
  region = var.region
}

# Automatically populated by OCI Resource Manager at runtime
variable "tenancy_ocid" {
  type = string
}

variable "region" {
  type = string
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

# Retrieve all active compartments in the tenancy
data "oci_identity_compartments" "all" {
  compartment_id            = var.tenancy_ocid
  compartment_id_in_subtree = true
  access_level              = "ANY"
  state                     = "ACTIVE"
}

# Fetch all OCI regional services (Object Storage, Vault, etc.) for the Service Gateway
data "oci_core_services" "all_oci_services" {
  filter {
    name   = "name"
    values = ["All .* Services In Oracle Services Network"]
    regex  = true
  }
}


locals {
  # Create a map of compartment objects keyed by their name
  #   cmp-dmzpublic
  #   cmp-dmzprivate
  #   cmp-internal
  #   cmp-network
  compartments_by_name = {
    for c in data.oci_identity_compartments.all.compartments : c.name => c
  }
}


# ==============================================================================
# VCN
resource "oci_core_vcn" "delasoft" {
  compartment_id = local.compartments_by_name["cmp-network"].id
  cidr_blocks    = var.vcn_cidrs
  display_name   = "vcn-delasoft"
  dns_label      = "vcndelasoft"
}

# ==============================================================================
# GATEWAYS
resource "oci_core_internet_gateway" "delasoft" {
  compartment_id = local.compartments_by_name["cmp-network"].id
  vcn_id         = oci_core_vcn.delasoft.id
  display_name   = "igw-delasoft"
  enabled        = true
}
resource "oci_core_nat_gateway" "delasoft" {
  compartment_id = local.compartments_by_name["cmp-network"].id
  vcn_id         = oci_core_vcn.delasoft.id
  display_name   = "natgw-delasoft"
  block_traffic  = false
}
resource "oci_core_service_gateway" "delasoft" {
  compartment_id = local.compartments_by_name["cmp-network"].id
  vcn_id         = oci_core_vcn.delasoft.id
  display_name   = "svcgw-delasoft"
  services {
    service_id = data.oci_core_services.all_oci_services.services[0].id
  }
}


# ==============================================================================
# ROUTE TABLES (Enforce Trust Zone Boundaries)
resource "oci_core_route_table" "dmzpublic" {
  compartment_id = local.compartments_by_name["cmp-network"].id
  vcn_id         = oci_core_vcn.delasoft.id
  display_name   = "rt-dmzpublic"
  route_rules {
    description       = "Default route to Internet Gateway"
    destination       = "0.0.0.0/0"
    destination_type  = "CIDR_BLOCK"
    network_entity_id = oci_core_internet_gateway.delasoft.id
  }
  route_rules {
    description       = "Private route to OCI Services (Vault, Object Storage)"
    destination       = data.oci_core_services.all_oci_services.services[0].cidr_block
    destination_type  = "SERVICE_CIDR_BLOCK"
    network_entity_id = oci_core_service_gateway.delasoft.id
  }
}
resource "oci_core_route_table" "dmzprivate" {
  compartment_id = local.compartments_by_name["cmp-network"].id
  vcn_id         = oci_core_vcn.delasoft.id
  display_name   = "rt-dmzprivate"
  route_rules {
    description       = "Outbound-only internet via NAT Gateway (SMS OTP & AV updates)"
    destination       = "0.0.0.0/0"
    destination_type  = "CIDR_BLOCK"
    network_entity_id = oci_core_nat_gateway.delasoft.id
  }
  route_rules {
    description       = "Private route to OCI Services (Vault, Object Storage)"
    destination       = data.oci_core_services.all_oci_services.services[0].cidr_block
    destination_type  = "SERVICE_CIDR_BLOCK"
    network_entity_id = oci_core_service_gateway.delasoft.id
  }
}
# ZERO route to 0.0.0.0/0 (Completely air-gapped from the internet)
resource "oci_core_route_table" "internal" {
  compartment_id = local.compartments_by_name["cmp-network"].id
  vcn_id         = oci_core_vcn.delasoft.id
  display_name   = "rt-internal"
  route_rules {
    description       = "Private route to OCI Services only (Backups & Vault KMS)"
    destination       = data.oci_core_services.all_oci_services.services[0].cidr_block
    destination_type  = "SERVICE_CIDR_BLOCK"
    network_entity_id = oci_core_service_gateway.delasoft.id
  }
}


# ==============================================================================
# SUBNETS
resource "oci_core_subnet" "dmzpublic-edgeweb" {
  compartment_id             = local.compartments_by_name["cmp-network"].id
  vcn_id                     = oci_core_vcn.delasoft.id
  cidr_block                 = var.subnet_cidrs["sn-dmzpublic-edgeweb"]
  display_name               =                  "sn-dmzpublic-edgeweb"
  dns_label                  = "dmzpublicedgeweb"
  prohibit_public_ip_on_vnic = false
  route_table_id             = oci_core_route_table.dmzpublic.id
}
resource "oci_core_subnet" "dmzprivate-webservice" {
  compartment_id             = local.compartments_by_name["cmp-network"].id
  vcn_id                     = oci_core_vcn.delasoft.id
  cidr_block                 = var.subnet_cidrs["sn-dmzprivate-webservice"]
  display_name               =                  "sn-dmzprivate-webservice"
  dns_label                  = "dmzprivatewebservice"
  prohibit_public_ip_on_vnic = true
  route_table_id             = oci_core_route_table.dmzprivate.id
}
resource "oci_core_subnet" "internal-apigateway" {
  compartment_id             = local.compartments_by_name["cmp-network"].id
  vcn_id                     = oci_core_vcn.delasoft.id
  cidr_block                 = var.subnet_cidrs["sn-internal-apigateway"]
  display_name               =                  "sn-internal-apigateway"
  dns_label                  = "internalapigateway"
  prohibit_public_ip_on_vnic = true
  route_table_id             = oci_core_route_table.internal.id
}
resource "oci_core_subnet" "internal-apifunction" {
  compartment_id             = local.compartments_by_name["cmp-network"].id
  vcn_id                     = oci_core_vcn.delasoft.id
  cidr_block                 = var.subnet_cidrs["sn-internal-apifunction"]
  display_name               =                  "sn-internal-apifunction"
  dns_label                  = "internalapifunction"
  prohibit_public_ip_on_vnic = true
  route_table_id             = oci_core_route_table.internal.id
}
resource "oci_core_subnet" "internal-database" {
  compartment_id             = local.compartments_by_name["cmp-network"].id
  vcn_id                     = oci_core_vcn.delasoft.id
  cidr_block                 = var.subnet_cidrs["sn-internal-database"]
  display_name               =                  "sn-internal-database"
  dns_label                  = "internaldatabase"
  prohibit_public_ip_on_vnic = true
  route_table_id             = oci_core_route_table.internal.id
}


# ==============================================================================
# OUTPUTS
output "vcn_id" {
  value = oci_core_vcn.delasoft.id
}
output "subnet_ids" {
  value = {
    zone2_public_dmz    = oci_core_subnet.dmzpublic-edgeweb.id
    zone3_private_app   = oci_core_subnet.dmzprivate-webservice.id
    zone4_isolated_data = oci_core_subnet.internal-database.id
  }
}

