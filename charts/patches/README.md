# Bundled Helm chart patches

The Spark operator 2.5.0 package includes
[spark-operator-2.5.0-external-tls.patch](spark-operator-2.5.0-external-tls.patch).
Helm dependency refreshes can replace the package with the upstream archive.
Reapply the patch before committing a refreshed package. From the repository
root, run the following with an upstream package:

```sh
patch_dir=$(mktemp -d)
helm pull spark-operator --repo https://kubeflow.github.io/spark-operator \
  --version 2.5.0 --untar --untardir "$patch_dir"
git -C "$patch_dir/spark-operator" apply "$PWD/charts/patches/spark-operator-2.5.0-external-tls.patch"
helm package "$patch_dir/spark-operator" -d charts/zipline-orchestration/charts
```
