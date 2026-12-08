# The checksum-verified upstream bundle separates YAML documents with ---.
BEGIN {
    RS = "\n---\n"
    print "# Modified from Altinity clickhouse-operator 0.26.3 (Apache-2.0)."
    print "# Changes: namespace/RBAC selection, pull policies, example-IP redaction, and removal of embedded credentials."
    print "# See THIRD_PARTY_NOTICES.md and LICENSES/Altinity-clickhouse-operator-Apache-2.0.txt."
}

# Use the cluster-scoped RBAC pair for this installation.
/\nkind: (Role|RoleBinding)\n/ { next }
# The deployment provisions this Secret separately in the operator namespace.
/\nkind: Secret\n/ && /\n  name: clickhouse-operator\n/ { next }

{
    if (NR > 1) printf "\n---\n"
    operator_config = ($0 ~ /\n  name: etc-clickhouse-operator-files\n/)
    lines = split($0, line, "\n")
    for (i = 1; i <= lines; i++) {
        if (line[i] !~ /# metadata.namespace:/)
            gsub(/kube-system/, ns, line[i])
        if (second != "" && line[i] == "      namespaces: []") {
            line[i] = "      namespaces: [\"^" ns "$\", \"^" second "$\"]"
            scopes++
        }
        if (operator_config) {
            # Keep clickhouse.access.secret, but remove upstream inline fallback values.
            sub(/^        username: .*/, "        username: \"\"", line[i])
            sub(/^        password: .*/, "        password: \"\"", line[i])
            sub(/^            password: .*/, "            password: \"\"", line[i])
        }
        sub(/image: altinity\//, "image: docker.io/altinity/", line[i])
        sub(/imagePullPolicy: Always/, "imagePullPolicy: IfNotPresent", line[i])
        sub(/_PULL_POLICY=Always/, "_PULL_POLICY=IfNotPresent", line[i])
        sub(/# status.podIP: [0-9.]+/, "# status.podIP: <pod-ip>", line[i])
        printf "%s%s", (i == 1 ? "" : "\n"), line[i]
    }
}
END { if (second != "" && scopes != 1) exit 1 }
