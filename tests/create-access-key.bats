#!/usr/bin/env bats

load helper

setup() {
  setup_stubs
  export OP_ITEM=$BATS_TEST_TMPDIR/op-item OP_EXISTS=0 OP_CREATE_FAILS=0 AWS_FAILS=0 DELETE_FAILS=0
  stub aws '
echo "aws $*" >>"$CALLS"
[[ $AWS_FAILS == 1 ]] && { echo "LimitExceeded" >&2; exit 254; }
[[ $2 == delete-access-key && $DELETE_FAILS == 1 ]] && exit 254
[[ $2 == create-access-key ]] || exit 0
cat <<JSON
{
    "title": "exitnode-aws",
    "category": "API_CREDENTIAL",
    "fields": [
        {
            "id": "access_key_id",
            "value": "AKIATESTKEY123"
        },
        {
            "id": "secret_access_key",
            "value": "s3cret/value"
        }
    ]
}
JSON'
  stub op '
echo "op $*" >>"$CALLS"
case $2 in
  list)
    printf "["
    printf "{\"title\": \"other\"}"
    for ((i = 0; i < OP_EXISTS; i++)); do printf ", {\"title\": \"exitnode-aws\"}"; done
    echo "]" ;;
  create) cat >"$OP_ITEM"; [[ $OP_CREATE_FAILS == 0 ]] ;;
esac'
}

@test "stores the new key in 1Password through stdin" {
  run "$REPO/bin/create-access-key" exitnode-aws
  [ "$status" -eq 0 ]
  [[ $output == *"Stored access key AKIATESTKEY123 in 1Password as Private/exitnode-aws"* ]]
  grep -q '^op item create --vault Private -$' "$CALLS"
  grep -q 's3cret/value' "$OP_ITEM"
  ! grep -q 's3cret' "$CALLS" || false
  [[ $output != *s3cret* ]]
}

@test "puts the title in the item" {
  run "$REPO/bin/create-access-key" exitnode-spare-aws
  [ "$status" -eq 0 ]
  grep -q "title: 'exitnode-spare-aws'" "$CALLS"
}

@test "refuses when an item with the title already exists" {
  OP_EXISTS=1 run "$REPO/bin/create-access-key" exitnode-aws
  [ "$status" -eq 1 ]
  [[ $output == *"already has 1 item(s) called exitnode-aws"* ]]
  ! grep -q '^aws ' "$CALLS" || false
}

@test "refuses when several items with the title already exist" {
  OP_EXISTS=2 run "$REPO/bin/create-access-key" exitnode-aws
  [ "$status" -eq 1 ]
  [[ $output == *"already has 2 item(s) called exitnode-aws"* ]]
  ! grep -q '^aws ' "$CALLS" || false
}

@test "counts an item whose title differs only in case" {
  stub op '
echo "op $*" >>"$CALLS"
[[ $2 == list ]] && echo "[{\"title\": \"Exitnode-AWS\"}]"; true'
  run "$REPO/bin/create-access-key" exitnode-aws
  [ "$status" -eq 1 ]
  [[ $output == *"already has 1 item(s) called exitnode-aws"* ]]
}

@test "creates no item when AWS refuses the key" {
  AWS_FAILS=1 run "$REPO/bin/create-access-key" exitnode-aws
  [ "$status" -ne 0 ]
  ! grep -q '^op item create' "$CALLS" || false
}

@test "deletes the key when 1Password can't store it" {
  OP_CREATE_FAILS=1 run "$REPO/bin/create-access-key" exitnode-aws
  [ "$status" -eq 1 ]
  grep -q '^aws iam delete-access-key --user-name exitnode-pi --access-key-id AKIATESTKEY123$' "$CALLS"
  [[ $output == *"deleted key AKIATESTKEY123"* ]]
}

@test "names the key when it can be neither stored nor deleted" {
  OP_CREATE_FAILS=1 DELETE_FAILS=1 run "$REPO/bin/create-access-key" exitnode-aws
  [ "$status" -eq 1 ]
  [[ $output == *"delete key AKIATESTKEY123 by hand"* ]]
}

@test "rejects a title that would break the query" {
  run "$REPO/bin/create-access-key" "it's"
  [ "$status" -eq 1 ]
  [ ! -s "$CALLS" ]
}

@test "requires a title" {
  run "$REPO/bin/create-access-key"
  [ "$status" -ne 0 ]
  [[ $output == *usage* ]]
}
