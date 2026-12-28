#!/bin/sh
# Builds PowerShell and its libpsl-native from pinned sources into /opt/powershell, for the RID of the build host.
# Microsoft publishes no PowerShell archive for linux-musl-arm64, so the CI image of that RID runs this script.
# It replicates build.psm1:Start-PSBuild as Alpine's aport does. The tools stage supplies the .NET SDK in /opt/dotnet;
# scripts/lib/CiImages.psm1 supplies the versions and digests from the reviewed lock.
set -eu
fetch='curl --fail --silent --show-error --location --proto =https --tlsv1.2 --retry 5 --retry-all-errors --retry-delay 3'
export DOTNET_ROOT=/opt/dotnet PATH="/opt/dotnet:$PATH" DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1 NUGET_PACKAGES=/tmp/nuget
work=/tmp/powershell-source
mkdir -p "$work"
cd "$work"

$fetch --output native.tar.gz "https://github.com/PowerShell/PowerShell-Native/archive/refs/tags/v$POWERSHELL_NATIVE_VERSION.tar.gz"
printf '%s  %s\n' "$POWERSHELL_NATIVE_SHA512" native.tar.gz | sha512sum -c -
tar -xzf native.tar.gz
cd "PowerShell-Native-$POWERSHELL_NATIVE_VERSION/src/libpsl-native"
# GCC 15 no longer builds the C++11 sources with -Werror: Alpine's gcc-15.patch.
sed -i 's/-std=c++11/-std=c++17/' CMakeLists.txt
# The tests need the googletest submodule, which the archive does not hold; ARM builds skip them already.
sed -i '/enable_testing()/d; /add_subdirectory(test)/d' CMakeLists.txt
cmake -B build -G Ninja -DCMAKE_BUILD_TYPE=MinSizeRel -DCMAKE_POLICY_VERSION_MINIMUM=3.5 >/dev/null
cmake --build build >/dev/null
native="$PWD/../powershell-unix/libpsl-native.so"
test -f "$native"
cd "$work"

$fetch --output powershell.tar.gz "https://github.com/PowerShell/PowerShell/archive/refs/tags/v$POWERSHELL_VERSION.tar.gz"
printf '%s  %s\n' "$POWERSHELL_SOURCE_SHA512" powershell.tar.gz | sha512sum -c -
tar -xzf powershell.tar.gz
cd "PowerShell-$POWERSHELL_VERSION"
# The build reads its version from git describe.
git init -q
git -c core.safecrlf=false add -f .
git -c user.name=ci -c user.email=ci@localhost commit -q -m source
git -c user.name=ci -c user.email=ci@localhost tag -a "v$POWERSHELL_VERSION" -m source
# The upstream feed is private: restore from nuget.org.
sed -i 's#<add key="powershell" value="[^"]*" />#<add key="nuget.org" value="https://api.nuget.org/v3/index.json" />#' nuget.config
grep -q 'api.nuget.org' nuget.config

# The source is pinned but the advisory database is not: an audit treated as an error would break the same build
# on a later day. The upstream build restores from a feed that publishes no advisories.
restore='dotnet restore -v q -p:NuGetAudit=false'
$restore --use-current-runtime -p:PublishReadyToRun=true src/powershell-unix
$restore src/TypeCatalogGen
$restore src/ResGen
$restore src/Modules
(cd src/ResGen && dotnet run --no-restore -v q >/dev/null)
cat > src/Microsoft.PowerShell.SDK/obj/Microsoft.PowerShell.SDK.csproj.TypeCatalog.targets <<'TARGETS'
<Project>
    <Target Name="_GetDependencies" DependsOnTargets="ResolveAssemblyReferencesDesignTime">
        <ItemGroup>
            <_RefAssemblyPath Include="%(_ReferencesFromRAR.OriginalItemSpec)%3B" Condition=" '%(_ReferencesFromRAR.NuGetPackageId)' != 'Microsoft.Management.Infrastructure' "/>
        </ItemGroup>
        <WriteLinesToFile File="$(_DependencyFile)" Lines="@(_RefAssemblyPath)" Overwrite="true" />
    </Target>
</Project>
TARGETS
dotnet msbuild src/Microsoft.PowerShell.SDK -t:_GetDependencies -p:DesignTimeBuild=true -p:_DependencyFile="$PWD/src/TypeCatalogGen/powershell.inc" -nologo -v:q
dotnet run --no-restore -v q --project src/TypeCatalogGen src/System.Management.Automation/CoreCLR/CorePsTypeCatalog.cs "$PWD/src/TypeCatalogGen/powershell.inc" >/dev/null
dotnet publish --configuration Linux src/powershell-unix --output /opt/powershell --self-contained --use-current-runtime --no-restore -p:PublishReadyToRun=true -nologo -clp:ErrorsOnly
install -m 755 "$native" /opt/powershell/libpsl-native.so
# The gallery modules that the official archive ships, restored by src/Modules.
for module in PackageManagement PowerShellGet Microsoft.PowerShell.Archive PSReadLine Microsoft.PowerShell.ThreadJob Microsoft.PowerShell.PSResourceGet; do
    package=$(echo "$module" | tr '[:upper:]' '[:lower:]')
    version=$(ls "$NUGET_PACKAGES/$package")
    test "$(echo "$version" | wc -l)" -eq 1
    rm -rf "/opt/powershell/Modules/$module"
    cp -r "$NUGET_PACKAGES/$package/$version" "/opt/powershell/Modules/$module"
done
chmod 755 /opt/powershell/pwsh
cd /
rm -rf "$work" "$NUGET_PACKAGES"
# Fails the stage unless the build runs and reports its version, CLR and RID.
/opt/powershell/pwsh -NoProfile -Command '"PowerShell {0}, CLR {1}, {2}" -f $PSVersionTable.PSVersion, [Environment]::Version, [Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier'
