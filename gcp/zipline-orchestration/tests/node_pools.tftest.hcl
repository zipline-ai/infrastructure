mock_provider "google" {
  mock_resource "google_service_account" {
    defaults = {
      name  = "projects/test-project/serviceAccounts/test-mock@test-project.iam.gserviceaccount.com"
      email = "test-mock@test-project.iam.gserviceaccount.com"
    }
  }
  mock_resource "google_compute_network" {
    defaults = { self_link = "projects/test-project/global/networks/test-vpc" }
  }
}
mock_provider "google-beta" {}
mock_provider "kubernetes" {}
mock_provider "helm" {}
mock_provider "random" {}

variables {
  orchestration = {
    deployment = { customer_name = "test", zipline_version = "test" }
  }
}

run "partial_override_keeps_other_defaults" {
  command = plan
  variables {
    gcp = {
      project_id = "test-project"
      region     = "us-central1"
      node_pools = {
        system       = { machine_type = "e2-standard-4", min_count = 0 }
        spark-driver = { min_count = 0 }
      }
    }
  }
  assert {
    condition = (
      local.node_pools["system"].machine_type == "e2-standard-4" &&
      local.node_pools["system"].min_count == 0 &&
      local.node_pools["system"].max_count == local.node_pools_defaults["system"].max_count &&
      local.node_pools["system"].labels == local.node_pools_defaults["system"].labels &&
      local.node_pools["spark-driver"].min_count == 0 &&
      local.node_pools["spark-driver"].machine_type == local.node_pools_defaults["spark-driver"].machine_type &&
      local.node_pools["spark-driver"].taints == local.node_pools_defaults["spark-driver"].taints &&
      local.node_pools["flink"] == local.node_pools_defaults["flink"]
    )
    error_message = "A partial node pool override must keep the fields it does not set."
  }
}

run "new_pool_is_added" {
  command = plan
  variables {
    gcp = {
      project_id = "test-project"
      region     = "us-central1"
      node_pools = {
        extra = {
          machine_type   = "e2-standard-4"
          capacity_type  = "on-demand"
          disk_size_gb   = 50
          min_count      = 0
          max_count      = 2
          initial_count  = 0
          labels         = { "zipline.ai/node-pool" = "extra" }
          taints         = []
          node_locations = ["us-central1-f"]
        }
      }
    }
  }
  assert {
    condition     = google_container_node_pool.pools["extra"].node_locations == toset(["us-central1-f"]) && length(google_container_node_pool.pools["system"].node_locations) == 0
    error_message = "node_locations must apply only to pools that set it."
  }
  assert {
    condition     = local.node_pools["extra"].max_count == 2 && contains(keys(local.node_pools), "system")
    error_message = "A new pool must be added next to the defaults."
  }
}
