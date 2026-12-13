# Switch alerts_enabled when the spare is swapped in (docs/MONITORING.md).
hosts = {
  "exit-node"       = { alerts_enabled = true }
  "exit-node-spare" = { alerts_enabled = false }
}
