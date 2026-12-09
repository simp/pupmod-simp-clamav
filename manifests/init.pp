# @summary Installs the command line ClamAV anti-virus scanner.
#
# If you wish to schedule a virus scan, you will need to create a cron job that
# is appropriate, or drop a script into the cron.* directory that is
# appropriate.
#
# @param enable
#   Disables/Enables clamav
#
#   * Toggles the clamscan cron job, selbooleans, rsync, and package
#     installation.
#   * When `false`, also stops and removes the `clamav-freshclam` updater,
#     whatever `enable_freshclam` is set to.
#
# @param manage_group_and_user
#   Optionally manage the clamav user and group.
#
#   * **DEPRECATED:** The EPEL packages create their own `clamupdate` user and
#     `virusgroup` group and nothing uses `clam`. Defaults to `false`; an
#     existing `clam` user and group are left in place.
#
# @param clamav_user
#   The clamav user, used only when `manage_group_and_user` is `true`.
#
# @param clamav_group
#   The clamav group, used only when `manage_group_and_user` is `true`.
#
# @param package_name
#   The name of clamav rpm package.
#
# @param enable_freshclam
#   Manage the `clamav-freshclam` updater, which keeps the definitions up to
#   date from the internet.
#
#   * `true`: installs the `clamav-freshclam` package and runs its
#     `clamav-freshclam` service.
#   * `false`: stops and disables the `clamav-freshclam` service, if present.
#     The package is left installed.
#   * `undef` (the default): leaves the updater alone.
#   * Any `/etc/cron.daily/freshclam` job from earlier versions of this module
#     is removed in every case.
#
# @param enable_data_rsync
#   If true, will use the SIMP rsync subsystem to pull down clamav DAT files.
#
#   * NOTE: `$enable_freshclam` takes precedence
#   * The rsync copy deletes files that freshclam writes, so this also stops
#     and disables the `clamav-freshclam` service.
#
# @param schedule_scan
#   If true, will enable the scheduled system scan.
#
#   * The default targets are *extremely* conservative so you will probably
#     want to adjust this.
#
# @param rsync_source
#   The rsync server source path for the clamav definitions.
#
#   * Setting this parameter to an empty String will disable the clamav rsync.
#
# @param rsync_server
#   The hostname or IP of the rsync server providing clamav definitions.
#
# @param rsync_timeout
#   The amount of time, in seconds, to wait for rsync to respond.
#
# @param package_ensure
#   The value used for package ensure attribute.
#
# @author Trevor Vaughan <tvaughan@onyxpoint.com>
#
class clamav (
  Boolean       $enable                = true,
  Boolean       $manage_group_and_user = false,
  String        $clamav_user           = 'clam',
  String        $clamav_group          = 'clam',
  String        $package_name          = 'clamav',
  Optional[Boolean] $enable_freshclam  = undef,
  Boolean       $enable_data_rsync     = false,
  Boolean       $schedule_scan         = true,
  # This needs to allow empty strings for follow on logic
  String        $rsync_source          = "clamav_${server_facts['environment']}/",
  Simplib::Host $rsync_server          = simplib::lookup('simp_options::rsync::server', { 'default_value' => '127.0.0.1' }),
  Integer       $rsync_timeout         = simplib::lookup('simp_options::rsync::timeout', { 'default_value' => 2 }),
  String[1]     $package_ensure        = simplib::lookup('simp_options::package_ensure', { 'default_value' => 'installed' }),
) {
  simplib::assert_metadata($module_name)

  # Setting simp_options::clamav to false disables this module and it will do nothing.
  # It will not remove clamav from a system.  See README for more information.
  if simplib::lookup('simp_options::clamav', { 'default_value' => true }) {
    if $schedule_scan {
      include 'clamav::set_schedule'
    }

    if $manage_group_and_user {
      simplib::deprecation('clamav::manage_group_and_user', 'clamav::manage_group_and_user is deprecated: the clamav packages create their own clamupdate user and nothing uses the clam user')
      group { $clamav_group:
        ensure    => 'present',
        allowdupe => false,
        gid       => '409'
      }
      user { $clamav_user:
        ensure     => 'present',
        allowdupe  => false,
        comment    => 'Clam Anti Virus Checker',
        uid        => '409',
        shell      => '/sbin/nologin',
        gid        => $clamav_group,
        home       => '/var/lib/clamav',
        membership => 'inclusive',
        require    => Group[$clamav_group]
      }
    }

    # Require the user and group if managing them, otherwise don't.
    $_clamav_package_enable = $enable ? { true => $package_ensure , default => 'absent' }
    # lint:ignore:unquoted_string_in_selector  the values are resource references, not unquoted strings (false positive)
    $_clamav_package_requires = $manage_group_and_user ? { true => [User[$clamav_user], Group[$clamav_group]], default => [] }
    # lint:endignore
    package { $package_name:
      ensure  => $_clamav_package_enable,
      require => $_clamav_package_requires,
    }

    # Older versions of this module ran freshclam from cron
    file { '/etc/cron.daily/freshclam': ensure => 'absent' }

    # enable => false turns the updater off, whatever enable_freshclam says
    $_freshclam = $enable ? { true => $enable_freshclam, default => false }
    $_rsync = $enable and $enable_data_rsync and $_freshclam != true and !empty($rsync_source)

    if $_freshclam == true {
      package { 'clamav-freshclam':
        ensure  => $package_ensure,
        require => Package[$package_name],
      }

      service { 'clamav-freshclam':
        ensure  => 'running',
        enable  => true,
        require => Package['clamav-freshclam'],
      }
    }
    elsif $_freshclam == false or $_rsync {
      # A no-op when the unit isn't installed
      service { 'clamav-freshclam':
        ensure => 'stopped',
        enable => false,
      }

      unless $enable {
        package { 'clamav-freshclam':
          ensure  => 'absent',
          require => Service['clamav-freshclam'],
        }
      }
    }

    if $_rsync {
      rsync { 'clamav':
        source  => $rsync_source,
        target  => '/var/lib/clamav',
        server  => $rsync_server,
        timeout => $rsync_timeout,
        delete  => true,
        require => Package[$package_name]
      }
    }

    if $facts['os']['selinux']['current_mode'] and $facts['os']['selinux']['current_mode'] != 'disabled' {
      $_selboolean_value = $enable ? { true => 'on', default => 'off' }
      selboolean { 'antivirus_can_scan_system':
        persistent => true,
        value      => $_selboolean_value
      }
    }
  }
}
