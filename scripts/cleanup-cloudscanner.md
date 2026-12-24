# Removing an Upwind CloudScanner from your OCI tenancy

`cleanup-cloudscanner.sh` removes one CloudScanner deployment and the scan volumes and backups it left behind. It shows
you everything first and deletes nothing until you confirm.

## Before you start

- Wait for Upwind to confirm that the scanner has been disabled on our side.
- Sign in to the OCI Console as a tenancy administrator, or as a user with the [permissions](#permissions) below.
- Have the `cleanup-cloudscanner.sh` file from Upwind ready.

## Steps

1. In the OCI Console, open **Cloud Shell** from the developer tools icon in the top bar.

2. Drag `cleanup-cloudscanner.sh` into the Cloud Shell window, or use **Upload** in the Cloud Shell menu. Then make it
   runnable:

   ```bash
   chmod +x cleanup-cloudscanner.sh
   ```

3. Find the scanner. This only reads:

   ```bash
   ./cleanup-cloudscanner.sh --discover
   ```

   Note the scanner ID (it starts with `ucsc-`), the region, and the compartment marked
   `scanner compartment: use this one`. If none is marked, use the compartment the scanner was deployed into.
   If several scanners are listed, repeat the remaining steps for each one you want to remove.

4. See what would be deleted. This only reads:

   ```bash
   ./cleanup-cloudscanner.sh --scanner-id SCANNER_ID --compartment-id COMPARTMENT_OCID --region REGION
   ```

   Check the list. If anything on it looks unfamiliar, stop and send the output to Upwind.

5. Delete the resources by adding `--execute`:

   ```bash
   ./cleanup-cloudscanner.sh --scanner-id SCANNER_ID --compartment-id COMPARTMENT_OCID --region REGION --execute
   ```

   Type the scanner ID when asked. **Deletion is permanent and cannot be undone.** Keep Cloud Shell open; the script can
   be quiet for several minutes while OCI shuts down instances.

6. Wait for `Done. No resources for SCANNER_ID remain in REGION.`

## What is removed

| Removed | Not touched |
| --- | --- |
| The scanner's instance pool, instances and instance configuration | Your own instances and disks |
| Temporary volumes and disk backups the scanner created | Backups you or your backup policies created |
| The scanner's VCN and its contents, if Upwind created it | A VCN or subnet you provided |
| | Upwind users, groups, policies, vault and secrets |

If you are leaving Upwind entirely, ask us how to remove the last row as well.

## If something goes wrong

It is always safe to run the script again. It looks everything up afresh and continues with what is left.

| Message | What to do |
| --- | --- |
| `Nothing found for this scanner` | Check the region and compartment against step 3, and your permissions. |
| `could not list` or `OCI Search failed` | Usually a missing permission. See below. |
| `contains resources Upwind did not create` | Something else is in the scanner's VCN. Move or remove what is listed, then run again. |
| `contains instances that are not scanner instances` | Detach the listed instances from the pool, then run again. |
| `were not created by its instance pool` | Someone launched these VMs from the scanner's configuration. Terminate them, or remove their `UpwindScannerId` tag to keep them, then run again. |
| `resource(s) left` | Wait a few minutes and run again. If it repeats, send Upwind the output. |
| Cloud Shell disconnected | Reconnect and run step 5 again. |

## Permissions

A tenancy administrator needs nothing extra. Otherwise, ask an administrator to add this policy in the root compartment,
and to remove it once the cleanup is finished:

```text
Allow group GROUP_NAME to use cloud-shell in tenancy
Allow group GROUP_NAME to inspect tenancies in tenancy
Allow group GROUP_NAME to manage instance-family in compartment id COMPARTMENT_OCID
Allow group GROUP_NAME to manage compute-management-family in compartment id COMPARTMENT_OCID
Allow group GROUP_NAME to manage virtual-network-family in compartment id COMPARTMENT_OCID
Allow group GROUP_NAME to manage volume-family in tenancy
```

If the group is not in the default identity domain, write it as `DOMAIN_NAME/GROUP_NAME`.

If the scanner runs in a network you provided and that network is in a different compartment, add:

```text
Allow group GROUP_NAME to use virtual-network-family in compartment id NETWORK_COMPARTMENT_OCID
```

`volume-family` covers the whole tenancy because the scanner stores each backup in the compartment of the disk it
scanned. With narrower access, OCI hides the backups you cannot see, and the script can report `Done` while some remain.
