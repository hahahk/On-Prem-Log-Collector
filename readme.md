# Log Collector Setup

This repository provisions a log collector host on Ubuntu. The setup is performed by running the
three scripts below in the order shown. Each script must be executed with `sudo`.

## Prerequisites

- Ubuntu Linux
- Root or `sudo` privileges
- Network connectivity to the upstream Wazuh manager and telemetry endpoints

## Installation

Run the scripts in the following sequence.

### 1. Configure the firewall

Sets up the UFW firewall rules and NAT port forwarding.

```bash
sudo bash setup_firewall.sh
```

### 2. Install Nginx

Installs Nginx together with the stream module and applies the required configuration.

```bash
sudo bash install_nginx.sh
```

### 3. Install Logstash

Installs and configures Logstash with the specified JVM heap size and persistent queue size.

```bash
sudo bash install_logstash.sh --jvm-mem 4g --queue-size 120gb
```

## Post-Installation: Wazuh Agent Configuration

After the log collector is provisioned, update the Wazuh agent configuration so that it forwards
data to the log collector instead of connecting directly to the Wazuh manager.

On each Wazuh agent, edit the manager address in the agent configuration and change it from the
Wazuh manager hostname (`telemetry-tasco-manager.azurites.io`) to the IP address of the log
collector. After applying the change, restart the Wazuh agent service so that it reports to the log
collector.
