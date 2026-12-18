
data "oci_core_network_security_groups" "nsg_webservice" {
  compartment_id = local.compartments_by_name["cmp-network"].id
  display_name   = "nsg-webservice-dmzprivate"
  vcn_id         = local.vcn_id
  state          = "AVAILABLE"
}

