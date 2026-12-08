mock_provider "helm" {}
mock_provider "kubernetes" {}

variables {
  polaris_token_broker = { existing_secret_name = "polaris-token-broker" }
  orchestration = {
    deployment = {
      customer_name   = "test"
      artifact_prefix = "s3://test/artifacts"
      zipline_version = "1.31.1"
    }
    database      = { host = "postgres" }
    secrets       = { external_secrets_enabled = false }
    data_explorer = { enabled = true }
    values        = { starrocks = { feConfig = { run_mode = "shared_data" } } }
  }
}

run "public_sources_by_default" {
  command = plan

  assert {
    condition     = helm_release.starrocks[0].chart == "https://github.com/StarRocks/starrocks-kubernetes-operator/releases/download/v1.11.7/kube-starrocks-1.11.7.tgz"
    error_message = "Without a registry the StarRocks chart must come from the images.json URL."
  }
  assert {
    condition     = helm_release.starrocks[0].version == jsondecode(file("${path.module}/../../images.json")).common.charts["kube-starrocks"].version
    error_message = "The StarRocks chart version must come from images.json."
  }
  assert {
    condition     = length([for v in helm_release.this.values : v if strcontains(v, "registry.example.com")]) == 0
    error_message = "Without a registry no image may be rewritten."
  }
}

run "registry_rewrites_charts_and_images" {
  command = plan
  variables {
    orchestration = merge(var.orchestration, { registry = "registry.example.com/zipline/" })
  }

  assert {
    condition     = helm_release.starrocks[0].repository == "oci://registry.example.com/zipline/charts" && helm_release.starrocks[0].chart == "kube-starrocks"
    error_message = "With a registry the StarRocks chart must come from <registry>/charts."
  }
  assert {
    condition     = yamldecode(helm_release.starrocks[0].values[0]).operator.starrocksOperator.image.repository == "registry.example.com/zipline/starrocks/operator"
    error_message = "The StarRocks operator image must come from the registry."
  }
  assert {
    condition = (
      yamldecode(helm_release.starrocks[0].values[0]).starrocks.starrocksFESpec.image.repository == "registry.example.com/zipline/starrocks/fe-ubuntu" &&
      yamldecode(helm_release.starrocks[0].values[0]).starrocks.starrocksCnSpec.image.repository == "registry.example.com/zipline/starrocks/cn-ubuntu"
    )
    error_message = "StarRocks FE and CN images must come from the registry."
  }
  assert {
    condition     = yamldecode(helm_release.this.values[0]).compute.sparkDefaults.image == "registry.example.com/zipline/ziplineai/spark:1.31.1" && yamldecode(helm_release.this.values[0]).orchestration.ui.image == "registry.example.com/zipline/ziplineai/web-ui"
    error_message = "Zipline images must come from the registry at the deployed release."
  }
  assert {
    condition     = yamldecode(helm_release.this.values[1]).starrocks.mysqlImage == "registry.example.com/zipline/library/mysql:8.0" && yamldecode(helm_release.this.values[0]).compute.warmPool.image == "registry.example.com/zipline/pause:3.9"
    error_message = "Docker Hub official images keep their library/ path, as the copy CLI writes them."
  }
  assert {
    condition     = yamldecode(helm_release.this.values[1])["ingress-nginx-ui"].controller.image.registry == "registry.example.com/zipline"
    error_message = "Bundled subchart images must come from the registry."
  }
}

run "explicit_images_override_registry" {
  command = plan
  variables {
    orchestration = merge(var.orchestration, {
      registry = "registry.example.com/zipline"
      compute = {
        spark_image             = "custom/spark:1"
        warm_pool               = { image = "custom/pause:1" }
        image_prepull_overrides = { pauseImage = "custom/pause:2" }
      }
      starrocks = { feImage = { repository = "custom/fe" } }
      values = {
        starrocks = { feConfig = { run_mode = "shared_data" }, mysqlImage = "custom/mysql:9" }
      }
    })
  }

  assert {
    condition     = yamldecode(helm_release.this.values[2]).starrocks.mysqlImage == "custom/mysql:9"
    error_message = "Caller values must be applied after the registry values."
  }
  assert {
    condition     = yamldecode(helm_release.this.values[0]).compute.sparkDefaults.image == "custom/spark:1"
    error_message = "An explicit compute.spark_image must win over the registry."
  }
  assert {
    condition = (
      yamldecode(helm_release.this.values[0]).compute.warmPool.image == "custom/pause:1" &&
      yamldecode(helm_release.this.values[0]).compute.imagePrepull.pauseImage == "custom/pause:2" &&
      !can(yamldecode(helm_release.this.values[1]).compute.warmPool) &&
      !can(yamldecode(helm_release.this.values[1]).compute.imagePrepull)
    )
    error_message = "Explicit compute.warm_pool.image and image_prepull_overrides.pauseImage must win over the registry."
  }
  assert {
    condition = (
      yamldecode(helm_release.starrocks[0].values[0]).starrocks.starrocksFESpec.image.repository == "custom/fe" &&
      yamldecode(helm_release.starrocks[0].values[0]).starrocks.starrocksCnSpec.image.repository == "registry.example.com/zipline/starrocks/cn-ubuntu"
    )
    error_message = "An explicit StarRocks image must win over the registry."
  }
}

run "reject_starrocks_chart_version" {
  command = plan
  variables {
    orchestration = merge(var.orchestration, {
      values = { starrocks = { feConfig = { run_mode = "shared_data" }, chartVersion = "1.11.6" } }
    })
  }
  expect_failures = [terraform_data.configuration_validation]
}
