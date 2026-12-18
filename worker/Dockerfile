# Rocky Linux 9 — required for Veeam.Backup.PowerShell module
FROM rockylinux:9

LABEL maintainer="AsBuiltReport Manager"
LABEL description="PowerShell worker - Rocky Linux 9 + Veeam + VMware PowerCLI"

# System deps
RUN dnf install -y -q epel-release && \
    dnf update -y -q && \
    dnf install -y -q ca-certificates graphviz tar gzip wget && \
    dnf clean all

# Pandoc from GitHub
RUN curl-minimal -fsSL https://github.com/jgm/pandoc/releases/download/3.2/pandoc-3.2-linux-amd64.tar.gz \
    | tar -xzf - --strip-components=2 -C /usr/local/bin pandoc-3.2/bin/pandoc || true

# PowerShell 7 + ASP.NET Core 8
RUN wget -q https://packages.microsoft.com/config/rhel/9/packages-microsoft-prod.rpm \
        -O /tmp/ms-prod.rpm && \
    dnf install -y /tmp/ms-prod.rpm && \
    dnf install -y powershell aspnetcore-runtime-8.0 && \
    rm /tmp/ms-prod.rpm && \
    dnf clean all

# Veeam PowerShell module for Linux.
# The module build must match the Backup Server (server 13.1.2.57 -> veeam-powershell 13.1.2.57).
# To follow a newer VBR release: change VEEAM_STREAM / VEEAM_RELEASE_RPM and bump VEEAM_REFRESH
# (bumping VEEAM_REFRESH also bypasses the Docker layer cache).
ARG VEEAM_STREAM=13.1
ARG VEEAM_RELEASE_RPM=veeam-optional-release-latest-13.1.2.57-1.x86_64.rpm
ARG VEEAM_REFRESH=2026-12-18-13.1.2.57
RUN echo "Veeam refresh: ${VEEAM_REFRESH}" && \
    VURL="https://repository.veeam.com/vsa/9.6/vbr/${VEEAM_STREAM}/mandatory/x86_64/${VEEAM_RELEASE_RPM}" && \
    echo "Downloading ${VURL}" && \
    curl -fSL --retry 5 --retry-delay 5 -o /tmp/veeam-release.rpm "${VURL}" && \
    ls -l /tmp/veeam-release.rpm && rpm -qip /tmp/veeam-release.rpm | head -8
RUN rpm -ivh --nosignature /tmp/veeam-release.rpm && rm -f /tmp/veeam-release.rpm && \
    ls -l /etc/yum.repos.d/ && cat /etc/yum.repos.d/veeam*.repo || true
RUN dnf clean all && dnf makecache -v 2>&1 | tail -20 && \
    dnf repoquery --disablerepo='*' --enablerepo='veeam*' veeam-powershell 2>&1 | tail -5 || true
RUN dnf install -y --refresh veeam-powershell 2>&1 | tail -40 ; \
    rpm -q veeam-powershell && dnf clean all

# Toolkit pinned to the last upstream commit (2026-01-13) that still has the Get-A9Vv/Get-A9Disk/... cmdlets the report script uses
# (upstream renamed/removed them in Feb-Mar 2026). Bump deliberately together with HPE-Storage-Report.ps1.
# HPE Storage Report dependencies: HPEStoragePowerShellToolkit + Posh-SSH; ImportExcel for Rightsizing Excel export
# The toolkit is Windows-oriented; patch-hpe-toolkit.sh fixes its upstream path/typo bugs so it works on Linux.
COPY reports/patch-hpe-toolkit.sh /tmp/patch-hpe-toolkit.sh
RUN dnf install -y -q git && dnf clean all && \
    git clone https://github.com/HewlettPackard/HPEStoragePowerShellToolkit /opt/HPEStoragePowerShellToolkit && \
    git -C /opt/HPEStoragePowerShellToolkit checkout 9811d9b71efcb5acbd58c7ddeb2efe326f82fe09 && \
    rm -rf /opt/HPEStoragePowerShellToolkit/.git && \
    sh /tmp/patch-hpe-toolkit.sh /opt/HPEStoragePowerShellToolkit && rm /tmp/patch-hpe-toolkit.sh && \
    pwsh -NonInteractive -Command "Set-PSRepository PSGallery -InstallationPolicy Trusted; Install-Module Posh-SSH,ImportExcel -Scope AllUsers -Force -AcceptLicense"

# VMware PowerCLI — use a script file to avoid shell escaping issues with backticks
COPY install-powercli.ps1 /tmp/install-powercli.ps1
RUN pwsh -NonInteractive -File /tmp/install-powercli.ps1 && rm /tmp/install-powercli.ps1

# AsBuiltReport modules
COPY install-modules.ps1 /tmp/install-modules.ps1
RUN pwsh -NonInteractive -File /tmp/install-modules.ps1 && rm /tmp/install-modules.ps1

# Validate Veeam module
RUN pwsh -NonInteractive -Command \
    "Import-Module /opt/veeam/powershell/Veeam.Backup.PowerShell/Veeam.Backup.PowerShell.psd1 -Force; Write-Host 'Veeam PS module OK'"

WORKDIR /app
COPY entrypoint.ps1 ./entrypoint.ps1
COPY worker.ps1     ./worker.ps1
COPY reports/       ./reports/

EXPOSE 8080
ENTRYPOINT ["pwsh", "-File", "/app/entrypoint.ps1"]
