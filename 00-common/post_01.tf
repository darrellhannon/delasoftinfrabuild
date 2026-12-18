
# Retrieve all active compartments in the tenancy
data "oci_identity_compartments" "all" {
  compartment_id            = var.tenancy_ocid
  compartment_id_in_subtree = true
  access_level              = "ANY"
  state                     = "ACTIVE"
}

locals {
  # Create a map of compartment objects keyed by their name
  #   cmp-infra
  #   cmp-dmzpublic
  #   cmp-dmzprivate
  #   cmp-internal
  #   cmp-network
  compartments_by_name = {
    for c in data.oci_identity_compartments.all.compartments : c.name => c
  }
}

