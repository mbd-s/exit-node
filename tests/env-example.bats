#!/usr/bin/env bats

@test "the settings template has no 1Password reference in a comment" {
  # op inject fills in references in comments too, braces or not.
  ! grep -nE '^[[:space:]]*#.*op://' "$BATS_TEST_DIRNAME/../pi/exitnode.env.example" || false
}
