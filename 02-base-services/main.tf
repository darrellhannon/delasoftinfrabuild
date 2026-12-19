
# ==============================================================================
# VCN
resource "oci_core_vcn" "delasoft" {
  compartment_id = local.compartments_by_name["cmp-network"].id
  cidr_blocks    = var.vcn_cidrs
  display_name   = "vcn-delasoft"
  dns_label      = "vcndelasoft"
}
# Adopt the VCNs default security list and clears all rules
resource "oci_core_default_security_list" "delasoft" {
  manage_default_resource_id = oci_core_vcn.delasoft.default_security_list_id
  display_name               = "Default Security List (Disabled)"
  # blank: removes all default rules ingress and egress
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
    description       = "Traffic for claude infrastructure"
    destination       = "10.11.0.0/16"
    destination_type  = "CIDR_BLOCK"
    network_entity_id = oci_core_drg.this.id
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
  dns_label                  = "dmzpublicedge"
  prohibit_public_ip_on_vnic = false
  route_table_id             = oci_core_route_table.dmzpublic.id
}
resource "oci_core_subnet" "dmzprivate-webservice" {
  compartment_id             = local.compartments_by_name["cmp-network"].id
  vcn_id                     = oci_core_vcn.delasoft.id
  cidr_block                 = var.subnet_cidrs["sn-dmzprivate-webservice"]
  display_name               =                  "sn-dmzprivate-webservice"
  dns_label                  = "dmzprivateweb"
  prohibit_public_ip_on_vnic = true
  route_table_id             = oci_core_route_table.dmzprivate.id
}
resource "oci_core_subnet" "internal-apigateway" {
  compartment_id             = local.compartments_by_name["cmp-network"].id
  vcn_id                     = oci_core_vcn.delasoft.id
  cidr_block                 = var.subnet_cidrs["sn-internal-apigateway"]
  display_name               =                  "sn-internal-apigateway"
  dns_label                  = "internalapigw"
  prohibit_public_ip_on_vnic = true
  route_table_id             = oci_core_route_table.internal.id
}
resource "oci_core_subnet" "internal-apifunction" {
  compartment_id             = local.compartments_by_name["cmp-network"].id
  vcn_id                     = oci_core_vcn.delasoft.id
  cidr_block                 = var.subnet_cidrs["sn-internal-apifunction"]
  display_name               =                  "sn-internal-apifunction"
  dns_label                  = "internalapifn"
  prohibit_public_ip_on_vnic = true
  route_table_id             = oci_core_route_table.internal.id
}
resource "oci_core_subnet" "internal-database" {
  compartment_id             = local.compartments_by_name["cmp-network"].id
  vcn_id                     = oci_core_vcn.delasoft.id
  cidr_block                 = var.subnet_cidrs["sn-internal-database"]
  display_name               =                  "sn-internal-database"
  dns_label                  = "internaldb"
  prohibit_public_ip_on_vnic = true
  route_table_id             = oci_core_route_table.internal.id
}


# ==============================================================================
resource "oci_core_drg" "this" {
  compartment_id = local.compartments_by_name["cmp-network"].id
  display_name   = "drg-delasoft"
}

resource "oci_core_drg_attachment" "delasoft" {
  drg_id = oci_core_drg.this.id
  vcn_id = oci_core_vcn.delasoft.id
}
resource "oci_core_drg_attachment" "claude" {
  drg_id = oci_core_drg.this.id
  vcn_id = var.vcn_id_claude
}

# Route traffic to/from VCNs via the DRG
resource "oci_core_route_table" "delasoft" {
  compartment_id = local.compartments_by_name["cmp-network"].id
  vcn_id         = oci_core_vcn.delasoft.id
  display_name   = "rt-vcn-delasoft"
  route_rules {
    destination       = "10.11.0.0/16"        # claude
    destination_type  = "CIDR_BLOCK"
    network_entity_id = oci_core_drg.this.id
  }
}
resource "oci_core_route_table" "claude" {
  compartment_id = local.compartments_by_name["cmp-network"].id
  vcn_id         = var.vcn_id_claude
  display_name   = "rt-vcn-claude"
  route_rules {
    destination       = "10.100.0.0/16"       # dmzpublic
    destination_type  = "CIDR_BLOCK"
    network_entity_id = oci_core_drg.this.id
  }
  route_rules {
    destination       = "10.101.0.0/16"       # dmzprivate
    destination_type  = "CIDR_BLOCK"
    network_entity_id = oci_core_drg.this.id
  }
  route_rules {
    destination       = "10.102.0.0/16"       # internal
    destination_type  = "CIDR_BLOCK"
    network_entity_id = oci_core_drg.this.id
  }
}

# ==============================================================================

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

