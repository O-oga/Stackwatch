#Requires -Version 5.1
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:SrcDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$script:AppDir = Split-Path -Parent $script:SrcDir
$script:EnginePath = Join-Path $script:SrcDir 'Stackwatch.Engine.ps1'
$script:IconPath = Join-Path $script:AppDir 'assets\stackwatch.ico'

. $script:EnginePath -AsLibrary
$script:ConsoleOutput = $false
Initialize-StackwatchStorage

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase

$script:AppUserModelId = 'Ooga.Stackwatch'
if (-not ('PortainerUpdater.AppIdentity' -as [type])) {
    Add-Type -TypeDefinition @'
using System.Runtime.InteropServices;
namespace PortainerUpdater {
    public static class AppIdentity {
        [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
        public static extern int SetCurrentProcessExplicitAppUserModelID(string appID);
    }
}
'@
}
[void][PortainerUpdater.AppIdentity]::SetCurrentProcessExplicitAppUserModelID($script:AppUserModelId)

if (-not ('PortainerUpdater.DwmHelper' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace PortainerUpdater {
    [StructLayout(LayoutKind.Sequential)]
    public struct Margins {
        public int Left;
        public int Right;
        public int Top;
        public int Bottom;
    }

    public static class DwmHelper {
        [DllImport("dwmapi.dll")]
        public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);

        [DllImport("dwmapi.dll")]
        public static extern int DwmExtendFrameIntoClientArea(IntPtr hwnd, ref Margins margins);

        public static void ApplyFrostChrome(IntPtr hwnd, bool dark) {
            Margins margins = new Margins { Left = -1, Right = -1, Top = -1, Bottom = -1 };
            DwmExtendFrameIntoClientArea(hwnd, ref margins);

            int darkValue = dark ? 1 : 0;
            int backdrop = 3;
            int caption = unchecked((int)0xFFFFFFFE);
            int text = dark ? 0x00F7F3EE : 0x003C3424;
            int border = dark ? 0x004A3A2A : 0x00CBD6C5;
            int corner = 2;

            DwmSetWindowAttribute(hwnd, 20, ref darkValue, 4);
            DwmSetWindowAttribute(hwnd, 38, ref backdrop, 4);
            DwmSetWindowAttribute(hwnd, 35, ref caption, 4);
            DwmSetWindowAttribute(hwnd, 36, ref text, 4);
            DwmSetWindowAttribute(hwnd, 34, ref border, 4);
            DwmSetWindowAttribute(hwnd, 33, ref corner, 4);
        }
    }
}
'@
}

function ConvertTo-Brush {
    param([Parameter(Mandatory = $true)][string]$Hex)
    return [System.Windows.Media.BrushConverter]::new().ConvertFromString($Hex)
}

function Get-WindowsAccentHex {
    try {
        $raw = [int64](Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\DWM' -ErrorAction Stop).AccentColor
        $r = $raw -band 0xFF
        $g = ($raw -shr 8) -band 0xFF
        $b = ($raw -shr 16) -band 0xFF
        return ('#{0:X2}{1:X2}{2:X2}' -f $r, $g, $b)
    }
    catch {
        return '#0078D4'
    }
}

function Get-SystemThemeName {
    try {
        $light = (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -ErrorAction Stop).AppsUseLightTheme
        if ([int]$light -eq 1) { return 'light' }
    }
    catch { }
    return 'dark'
}

function Get-UiConfigObject {
    if (-not (Test-Path -LiteralPath $script:UiConfigPath)) {
        return $null
    }

    try {
        return Get-Content -LiteralPath $script:UiConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
    }
    catch {
        return $null
    }
}

function Get-SavedThemePreference {
    $config = Get-UiConfigObject
    if ($null -eq $config) { return 'system' }
    $theme = [string]$config.theme
    if ($theme -in @('system', 'light', 'dark')) {
        return $theme
    }
    return 'system'
}

function Get-SavedLanguagePreference {
    $config = Get-UiConfigObject
    if ($null -eq $config) { return 'en' }
    $language = [string]$config.language
    if ($language -in @('en', 'ru')) {
        return $language
    }
    return 'en'
}

function Get-SavedStatusPanelVisible {
    $config = Get-UiConfigObject
    if ($null -eq $config) { return $true }
    if ($config.PSObject.Properties['statusPanelVisible']) {
        return [bool]$config.statusPanelVisible
    }
    return $true
}

function Save-UiPreferences {
    Save-JsonFile -Path $script:UiConfigPath -Value @{
        theme               = $script:ThemePreference
        language            = $script:Language
        statusPanelVisible  = [bool]$script:StatusPanelVisible
    }
}

function Resolve-EffectiveTheme {
    param([Parameter(Mandatory = $true)][string]$Preference)

    if ($Preference -eq 'system') {
        return Get-SystemThemeName
    }
    return $Preference
}

function Set-NativeTitleBar {
    param(
        [Parameter(Mandatory = $true)][System.Windows.Window]$Window,
        [Parameter(Mandatory = $true)][bool]$Dark
    )

    try {
        $hwnd = [System.Windows.Interop.WindowInteropHelper]::new($Window).Handle
        if ($hwnd -eq [IntPtr]::Zero) { return }

        $source = [System.Windows.Interop.HwndSource]::FromHwnd($hwnd)
        if ($null -ne $source -and $null -ne $source.CompositionTarget) {
            $source.CompositionTarget.BackgroundColor = [System.Windows.Media.Colors]::Transparent
        }

        [PortainerUpdater.DwmHelper]::ApplyFrostChrome($hwnd, $Dark)
    }
    catch {
        # Title bar styling is cosmetic.
    }
}

$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Stackwatch"
        Width="1280" Height="780"
        MinWidth="1080" MinHeight="660"
        WindowStartupLocation="CenterScreen"
        Background="#33F4FBFC"
        FontFamily="Segoe UI Variable Text, Segoe UI"
        FontSize="14"
        Foreground="#24343C">
  <Window.Resources>
    <SolidColorBrush x:Key="ScrollThumbBrush" Color="#C890A0A8"/>
    <SolidColorBrush x:Key="ScrollTrackBrush" Color="#00000000"/>
    <SolidColorBrush x:Key="AccentBrush" Color="#FF0078D4"/>
    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="#24343C"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="CheckBox">
            <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
              <Border x:Name="Box" Width="18" Height="18" CornerRadius="5" BorderThickness="1.5"
                      BorderBrush="#99A0A8B0" Background="#33FFFFFF" VerticalAlignment="Center">
                <Path x:Name="CheckMark" Data="M 3.4 9.1 L 7.1 12.7 L 14.4 4.6" Stroke="White"
                      StrokeThickness="2" StrokeStartLineCap="Round" StrokeEndLineCap="Round"
                      Visibility="Collapsed"/>
              </Border>
              <ContentPresenter Margin="8,0,0,0" VerticalAlignment="Center" RecognizesAccessKey="True"/>
            </StackPanel>
            <ControlTemplate.Triggers>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="Box" Property="Background" Value="{DynamicResource AccentBrush}"/>
                <Setter TargetName="Box" Property="BorderBrush" Value="{DynamicResource AccentBrush}"/>
                <Setter TargetName="CheckMark" Property="Visibility" Value="Visible"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter Property="Opacity" Value="0.45"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="ProgressBar">
      <Setter Property="Height" Value="12"/>
      <Setter Property="Foreground" Value="{DynamicResource AccentBrush}"/>
      <Setter Property="Background" Value="#55FFFFFF"/>
      <Setter Property="BorderBrush" Value="#66FFFFFF"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ProgressBar">
            <Border x:Name="PART_Track" Background="{TemplateBinding Background}"
                    BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1"
                    CornerRadius="6" ClipToBounds="True">
              <Border x:Name="PART_Indicator" HorizontalAlignment="Left"
                      Background="{TemplateBinding Foreground}" CornerRadius="6"/>
            </Border>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="ScrollBar">
      <Setter Property="Background" Value="{StaticResource ScrollTrackBrush}"/>
      <Setter Property="Width" Value="12"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ScrollBar">
            <Grid Background="{TemplateBinding Background}">
              <Track x:Name="PART_Track" IsDirectionReversed="True">
                <Track.DecreaseRepeatButton>
                  <RepeatButton Command="ScrollBar.PageUpCommand" Opacity="0" Focusable="False"/>
                </Track.DecreaseRepeatButton>
                <Track.IncreaseRepeatButton>
                  <RepeatButton Command="ScrollBar.PageDownCommand" Opacity="0" Focusable="False"/>
                </Track.IncreaseRepeatButton>
                <Track.Thumb>
                  <Thumb>
                    <Thumb.Template>
                      <ControlTemplate TargetType="Thumb">
                        <Border Background="{StaticResource ScrollThumbBrush}" CornerRadius="4" Margin="2,3"/>
                      </ControlTemplate>
                    </Thumb.Template>
                  </Thumb>
                </Track.Thumb>
              </Track>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
      <Style.Triggers>
        <Trigger Property="Orientation" Value="Horizontal">
          <Setter Property="Width" Value="Auto"/>
          <Setter Property="Height" Value="12"/>
          <Setter Property="Template">
            <Setter.Value>
              <ControlTemplate TargetType="ScrollBar">
                <Grid Background="{TemplateBinding Background}">
                  <Track x:Name="PART_Track">
                    <Track.DecreaseRepeatButton>
                      <RepeatButton Command="ScrollBar.PageLeftCommand" Opacity="0" Focusable="False"/>
                    </Track.DecreaseRepeatButton>
                    <Track.IncreaseRepeatButton>
                      <RepeatButton Command="ScrollBar.PageRightCommand" Opacity="0" Focusable="False"/>
                    </Track.IncreaseRepeatButton>
                    <Track.Thumb>
                      <Thumb>
                        <Thumb.Template>
                          <ControlTemplate TargetType="Thumb">
                            <Border Background="{StaticResource ScrollThumbBrush}" CornerRadius="4" Margin="3,2"/>
                          </ControlTemplate>
                        </Thumb.Template>
                      </Thumb>
                    </Track.Thumb>
                  </Track>
                </Grid>
              </ControlTemplate>
            </Setter.Value>
          </Setter>
        </Trigger>
      </Style.Triggers>
    </Style>
    <Style TargetType="Button">
      <Setter Property="Background" Value="#B8FFFFFF"/>
      <Setter Property="Foreground" Value="#24343C"/>
      <Setter Property="BorderBrush" Value="#99FFFFFF"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="14,8"/>
      <Setter Property="Margin" Value="0,0,10,0"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FontSize" Value="14"/>
      <Setter Property="FontFamily" Value="Segoe UI Variable Text, Segoe UI"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border Background="{TemplateBinding Background}"
                    BorderBrush="{TemplateBinding BorderBrush}"
                    BorderThickness="{TemplateBinding BorderThickness}"
                    CornerRadius="10"
                    Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
      <Style.Triggers>
        <Trigger Property="IsMouseOver" Value="True">
          <Setter Property="Background" Value="#E6FFFFFF"/>
        </Trigger>
        <Trigger Property="IsEnabled" Value="False">
          <Setter Property="Opacity" Value="0.45"/>
        </Trigger>
      </Style.Triggers>
    </Style>
    <Style x:Key="ThemeIconButton" TargetType="Button">
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Padding" Value="0"/>
      <Setter Property="Margin" Value="0"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FontFamily" Value="Segoe Fluent Icons, Segoe MDL2 Assets"/>
      <Setter Property="FontSize" Value="14"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border Background="Transparent">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="SliderTextButton" TargetType="Button">
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Padding" Value="0"/>
      <Setter Property="Margin" Value="0"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FontFamily" Value="Segoe UI Variable Text, Segoe UI"/>
      <Setter Property="FontSize" Value="12"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border Background="Transparent">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="IconChromeButton" TargetType="Button">
      <Setter Property="Background" Value="#B8FFFFFF"/>
      <Setter Property="Foreground" Value="#24343C"/>
      <Setter Property="BorderBrush" Value="#99FFFFFF"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="0"/>
      <Setter Property="Margin" Value="8,0,0,0"/>
      <Setter Property="Width" Value="36"/>
      <Setter Property="Height" Value="36"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FontFamily" Value="Segoe Fluent Icons, Segoe MDL2 Assets"/>
      <Setter Property="FontSize" Value="14"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border Background="{TemplateBinding Background}"
                    BorderBrush="{TemplateBinding BorderBrush}"
                    BorderThickness="{TemplateBinding BorderThickness}"
                    CornerRadius="18"
                    Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="DataGrid">
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="BorderBrush" Value="Transparent"/>
      <Setter Property="HeadersVisibility" Value="Column"/>
      <Setter Property="GridLinesVisibility" Value="All"/>
      <Setter Property="CanUserAddRows" Value="False"/>
      <Setter Property="IsReadOnly" Value="False"/>
      <Setter Property="SelectionMode" Value="Single"/>
      <Setter Property="AutoGenerateColumns" Value="False"/>
      <Setter Property="RowDetailsVisibilityMode" Value="Collapsed"/>
      <Setter Property="RowHeight" Value="44"/>
      <Setter Property="FontFamily" Value="Segoe UI Variable Text, Segoe UI"/>
      <Setter Property="HorizontalScrollBarVisibility" Value="Disabled"/>
    </Style>
    <Style TargetType="DataGridColumnHeader">
      <Setter Property="Padding" Value="14,10"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="VerticalContentAlignment" Value="Center"/>
      <Setter Property="HorizontalContentAlignment" Value="Left"/>
    </Style>
    <Style TargetType="DataGridCell">
      <Setter Property="Padding" Value="14,0"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="VerticalContentAlignment" Value="Center"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
    </Style>
    <Style TargetType="DataGridRow">
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="MinHeight" Value="44"/>
    </Style>
    <Style x:Key="GridCellText" TargetType="TextBlock">
      <Setter Property="VerticalAlignment" Value="Center"/>
      <Setter Property="TextTrimming" Value="CharacterEllipsis"/>
      <Setter Property="TextWrapping" Value="NoWrap"/>
    </Style>
  </Window.Resources>

  <Grid Margin="18">
    <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="*"/>
      <RowDefinition Height="Auto"/>
    </Grid.RowDefinitions>

    <DockPanel Grid.Row="0" Margin="0,0,0,14">
      <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Top">
        <Border x:Name="LangSlider" Width="86" Height="36" CornerRadius="18" BorderThickness="1">
          <Grid>
            <Border x:Name="LangThumb" Width="38" Height="30" CornerRadius="15"
                    HorizontalAlignment="Left" VerticalAlignment="Center" Margin="3,0,0,0"/>
            <UniformGrid Columns="2">
              <Button x:Name="LangEnButton" Style="{StaticResource SliderTextButton}" Content="EN" ToolTip="English"/>
              <Button x:Name="LangRuButton" Style="{StaticResource SliderTextButton}" Content="RU" ToolTip="Русский"/>
            </UniformGrid>
          </Grid>
        </Border>
        <Border x:Name="ThemeSlider" Width="126" Height="36" CornerRadius="18" BorderThickness="1" Margin="8,0,0,0">
          <Grid>
            <Border x:Name="ThemeThumb" Width="38" Height="30" CornerRadius="15"
                    HorizontalAlignment="Left" VerticalAlignment="Center" Margin="3,0,0,0"/>
            <UniformGrid Columns="3">
              <Button x:Name="ThemeSystemButton" Style="{StaticResource ThemeIconButton}" Content="&#xE7F4;" ToolTip="System"/>
              <Button x:Name="ThemeLightButton" Style="{StaticResource ThemeIconButton}" Content="&#xE706;" ToolTip="Light"/>
              <Button x:Name="ThemeDarkButton" Style="{StaticResource ThemeIconButton}" Content="&#xE708;" ToolTip="Dark"/>
            </UniformGrid>
          </Grid>
        </Border>
        <Button x:Name="SettingsButton" Style="{StaticResource IconChromeButton}" Content="&#xE713;" ToolTip="Settings"/>
        <Button x:Name="StatusToggleButton" Style="{StaticResource IconChromeButton}" Content="&#xE89F;" ToolTip="Status"/>
      </StackPanel>
      <StackPanel>
        <TextBlock x:Name="TitleText" Text="Stackwatch" FontSize="24" FontWeight="SemiBold"
                   FontFamily="Segoe UI Variable Display, Segoe UI Variable Text, Segoe UI"/>
        <TextBlock x:Name="SubtitleText" Text="Check image digests and update only outdated stacks" Margin="0,4,0,12"/>
        <StackPanel Orientation="Horizontal">
          <Button x:Name="CheckButton"/>
          <Button x:Name="UpdateButton"/>
          <Button x:Name="ForceButton"/>
        </StackPanel>
      </StackPanel>
    </DockPanel>

    <Grid Grid.Row="1">
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="*"/>
        <ColumnDefinition x:Name="StatusColumn" Width="320"/>
      </Grid.ColumnDefinitions>

      <Border x:Name="TableBorder" Grid.Column="0" BorderThickness="1" CornerRadius="14" Padding="0" ClipToBounds="True">
        <DataGrid x:Name="StacksGrid" Margin="0,0,0,4"
                  ScrollViewer.VerticalScrollBarVisibility="Auto"
                  ScrollViewer.HorizontalScrollBarVisibility="Disabled"
                  ScrollViewer.CanContentScroll="True">
          <DataGrid.Columns>
            <DataGridTemplateColumn Width="48" IsReadOnly="False">
              <DataGridTemplateColumn.CellTemplate>
                <DataTemplate>
                  <CheckBox IsChecked="{Binding IsSelected, Mode=TwoWay, UpdateSourceTrigger=PropertyChanged}"
                            HorizontalAlignment="Center" VerticalAlignment="Center"/>
                </DataTemplate>
              </DataGridTemplateColumn.CellTemplate>
            </DataGridTemplateColumn>
            <DataGridTemplateColumn Header="Stack" Width="140" IsReadOnly="True">
              <DataGridTemplateColumn.CellTemplate>
                <DataTemplate>
                  <TextBlock Text="{Binding Name}" Style="{StaticResource GridCellText}" ToolTip="{Binding Name}"/>
                </DataTemplate>
              </DataGridTemplateColumn.CellTemplate>
            </DataGridTemplateColumn>
            <DataGridTemplateColumn Header="Status" Width="150" IsReadOnly="True">
              <DataGridTemplateColumn.CellTemplate>
                <DataTemplate>
                  <TextBlock Text="{Binding Status}" Style="{StaticResource GridCellText}" ToolTip="{Binding Status}"/>
                </DataTemplate>
              </DataGridTemplateColumn.CellTemplate>
            </DataGridTemplateColumn>
            <DataGridTemplateColumn Header="Images" Width="240" IsReadOnly="True">
              <DataGridTemplateColumn.CellTemplate>
                <DataTemplate>
                  <TextBlock Text="{Binding Summary}" Style="{StaticResource GridCellText}" ToolTip="{Binding Summary}"/>
                </DataTemplate>
              </DataGridTemplateColumn.CellTemplate>
            </DataGridTemplateColumn>
            <DataGridTemplateColumn Header="Details" Width="*" IsReadOnly="True">
              <DataGridTemplateColumn.CellTemplate>
                <DataTemplate>
                  <TextBlock Text="{Binding ErrorSummary}" Style="{StaticResource GridCellText}" ToolTip="{Binding ErrorSummary}"/>
                </DataTemplate>
              </DataGridTemplateColumn.CellTemplate>
            </DataGridTemplateColumn>
          </DataGrid.Columns>
          <DataGrid.RowDetailsTemplate>
            <DataTemplate>
              <Border Margin="12,4,12,10" Padding="10" CornerRadius="8" Background="#33FFFFFF">
                <ItemsControl ItemsSource="{Binding Details}">
                  <ItemsControl.ItemTemplate>
                    <DataTemplate>
                      <TextBlock Text="{Binding}" TextWrapping="Wrap" Margin="0,0,0,4"
                                 FontFamily="Cascadia Mono, Consolas"/>
                    </DataTemplate>
                  </ItemsControl.ItemTemplate>
                </ItemsControl>
              </Border>
            </DataTemplate>
          </DataGrid.RowDetailsTemplate>
        </DataGrid>
      </Border>

      <Border x:Name="StatusBorder" Grid.Column="1" Margin="14,0,0,0" BorderThickness="1" CornerRadius="14" Padding="12" ClipToBounds="True">
        <DockPanel>
          <DockPanel DockPanel.Dock="Top" Margin="0,0,0,8">
            <Button x:Name="HideStatusButton" DockPanel.Dock="Right" Style="{StaticResource ThemeIconButton}"
                    Content="&#xE89F;" Width="24" Height="24" ToolTip="Hide"/>
            <TextBlock x:Name="StatusTitle" Text="Progress log" VerticalAlignment="Center" FontWeight="SemiBold"/>
          </DockPanel>
          <ListBox x:Name="StatusList" Background="Transparent" BorderThickness="0"
                   FontFamily="Cascadia Mono, Consolas" FontSize="12"
                   ScrollViewer.HorizontalScrollBarVisibility="Disabled"
                   ScrollViewer.VerticalScrollBarVisibility="Auto">
            <ListBox.ItemTemplate>
              <DataTemplate>
                <TextBlock Text="{Binding}" TextWrapping="Wrap" FontFamily="Cascadia Mono, Consolas" FontSize="12"/>
              </DataTemplate>
            </ListBox.ItemTemplate>
          </ListBox>
        </DockPanel>
      </Border>
    </Grid>

    <StackPanel Grid.Row="2" Margin="0,14,0,0">
      <DockPanel Margin="0,0,0,8">
        <TextBlock x:Name="ProgressLabel" Text="Ready to check"/>
        <TextBlock x:Name="ProgressValue" Text="0%" HorizontalAlignment="Right"/>
      </DockPanel>
      <ProgressBar x:Name="WorkProgress" Height="12" Minimum="0" Maximum="100" Value="0"/>
    </StackPanel>
  </Grid>
</Window>
'@

$reader = New-Object System.Xml.XmlNodeReader ([xml]$xaml)
$window = [Windows.Markup.XamlReader]::Load($reader)

$checkButton = $window.FindName('CheckButton')
$updateButton = $window.FindName('UpdateButton')
$forceButton = $window.FindName('ForceButton')
$stacksGrid = $window.FindName('StacksGrid')
$progressBar = $window.FindName('WorkProgress')
$progressLabel = $window.FindName('ProgressLabel')
$progressValue = $window.FindName('ProgressValue')
$statusList = $window.FindName('StatusList')
$langEnButton = $window.FindName('LangEnButton')
$langRuButton = $window.FindName('LangRuButton')
$langSlider = $window.FindName('LangSlider')
$langThumb = $window.FindName('LangThumb')
$themeSlider = $window.FindName('ThemeSlider')
$themeThumb = $window.FindName('ThemeThumb')
$themeSystemButton = $window.FindName('ThemeSystemButton')
$themeLightButton = $window.FindName('ThemeLightButton')
$themeDarkButton = $window.FindName('ThemeDarkButton')
$settingsButton = $window.FindName('SettingsButton')
$statusToggleButton = $window.FindName('StatusToggleButton')
$hideStatusButton = $window.FindName('HideStatusButton')
$titleText = $window.FindName('TitleText')
$subtitleText = $window.FindName('SubtitleText')
$tableBorder = $window.FindName('TableBorder')
$statusBorder = $window.FindName('StatusBorder')
$statusTitle = $window.FindName('StatusTitle')
$statusColumn = $window.FindName('StatusColumn')

if (Test-Path -LiteralPath $script:IconPath) {
    $window.Icon = [System.Windows.Media.Imaging.BitmapFrame]::Create([Uri]$script:IconPath)
}

$script:Rows = New-Object System.Collections.ObjectModel.ObservableCollection[object]
$stacksGrid.ItemsSource = $script:Rows
$script:IsBusy = $false
$script:Worker = $null
$script:WorkerHandle = $null
$script:Queue = $null
$script:PendingAction = $null
$script:LastReports = @()
$script:SelectedStacks = New-Object System.Collections.Generic.List[string]
$script:ProgressLabelRaw = ''
$script:StatusMessages = New-Object System.Collections.Generic.List[object]
$script:ThemePreference = Get-SavedThemePreference
$script:EffectiveTheme = Resolve-EffectiveTheme -Preference $script:ThemePreference
$script:Language = Get-SavedLanguagePreference
$script:StatusPanelVisible = Get-SavedStatusPanelVisible
$script:AccentHex = Get-WindowsAccentHex
$script:UiReady = $false

$script:Strings = @{
    ru = @{
        WindowTitle = 'Stackwatch'
        Subtitle = 'Проверка digest и обновление только нужных стеков'
        Check = 'Проверить'
        Update = 'Обновить устаревшие'
        Force = 'Принудительно'
        UpdateSelected = 'Обновить выбранные'
        ForceSelected = 'Принудительно выбранные'
        ConfirmSelectedTitle = 'Обновить выбранные стеки?'
        ConfirmForceSelectedTitle = 'Принудительно обновить выбранные стеки?'
        NothingSelectedToUpdate = 'Среди выбранных стеков обновлять нечего.'
        ColSelect = ''
        ColStack = 'Стек'
        ColStatus = 'Статус'
        ColImages = 'Образы'
        ColDetails = 'Описание'
        Ready = 'Готово к проверке'
        StatusTitle = 'Статусы выполнения'
        StartHint = 'Окно готово. Нажмите «Проверить», чтобы начать.'
        Starting = 'Запуск задачи...'
        NothingToUpdate = 'Обновлять нечего.'
        ConfirmTitle = 'Обновить стеки?'
        ConfirmForceTitle = 'Принудительно обновить все стеки?'
        ConfirmBody = "Будут обновлены стеки:`n{0}"
        Confirmed = 'Подтверждено, начинаю обновление...'
        Cancelled = 'Обновление отменено.'
        CloseBusy = 'Сейчас выполняется задача. Закрыть окно?'
        CloseTitle = 'Stackwatch'
        ThemeSystem = 'Системная тема'
        ThemeLight = 'Светлая тема'
        ThemeDark = 'Тёмная тема'
        LangChanged = 'Язык: RU'
        Settings = 'Настройки'
        ShowStatus = 'Показать статусы'
        HideStatus = 'Скрыть статусы'
        SettingsTitle = 'Настройки'
        SetupTitle = 'Первоначальная настройка'
        UrlLabel = 'URL Portainer'
        TokenLabel = 'API-токен'
        TokenKeep = 'Оставьте пустым, чтобы не менять текущий токен'
        TestConnection = 'Проверить соединение'
        ConnectionOk = 'Соединение установлено.'
        WatchedStacks = 'Отслеживаемые стеки'
        StackServices = 'Сервисы выбранного стека'
        TrackService = 'Проверять'
        Save = 'Сохранить'
        Cancel = 'Отмена'
        NeedUrl = 'Укажите URL Portainer.'
        NeedToken = 'Укажите API-токен.'
        NeedStack = 'Выберите хотя бы один стек.'
        SettingsSaved = 'Настройки сохранены.'
        SetupCancelled = 'Настройка отменена.'
        LoadServices = 'Загрузка сервисов...'
        DuplicateHint = 'id {0}'
        RunningHint = 'запущен'
        StoppedHint = 'остановлен'
        Pulling = 'Скачивание'
        Redeploying = 'Переразвёртывание'
        statusActual = 'актуален'
        statusPinned = 'закреплён'
        statusSkipped = 'пропущен'
        statusUpdate = 'есть обновление'
        statusError = 'ошибка проверки'
        statusUnknown = 'неизвестен'
        statusPinMismatch = 'pin не совпадает'
    }
    en = @{
        WindowTitle = 'Stackwatch'
        Subtitle = 'Check image digests and update only outdated stacks'
        Check = 'Check'
        Update = 'Update outdated'
        Force = 'Force update'
        UpdateSelected = 'Update selected'
        ForceSelected = 'Force selected'
        ConfirmSelectedTitle = 'Update selected stacks?'
        ConfirmForceSelectedTitle = 'Force update selected stacks?'
        NothingSelectedToUpdate = 'None of the selected stacks need an update.'
        ColSelect = ''
        ColStack = 'Stack'
        ColStatus = 'Status'
        ColImages = 'Images'
        ColDetails = 'Details'
        Ready = 'Ready to check'
        StatusTitle = 'Progress log'
        StartHint = 'Ready. Click Check to start.'
        Starting = 'Starting...'
        NothingToUpdate = 'Nothing to update.'
        ConfirmTitle = 'Update stacks?'
        ConfirmForceTitle = 'Force update all stacks?'
        ConfirmBody = "These stacks will be updated:`n{0}"
        Confirmed = 'Confirmed, starting update...'
        Cancelled = 'Update cancelled.'
        CloseBusy = 'A task is still running. Close the window?'
        CloseTitle = 'Stackwatch'
        ThemeSystem = 'System theme'
        ThemeLight = 'Light theme'
        ThemeDark = 'Dark theme'
        LangChanged = 'Language: EN'
        Settings = 'Settings'
        ShowStatus = 'Show progress log'
        HideStatus = 'Hide progress log'
        SettingsTitle = 'Settings'
        SetupTitle = 'First-time setup'
        UrlLabel = 'Portainer URL'
        TokenLabel = 'API token'
        TokenKeep = 'Leave empty to keep the current token'
        TestConnection = 'Test connection'
        ConnectionOk = 'Connection succeeded.'
        WatchedStacks = 'Watched stacks'
        StackServices = 'Services of the selected stack'
        TrackService = 'Check'
        Save = 'Save'
        Cancel = 'Cancel'
        NeedUrl = 'Enter the Portainer URL.'
        NeedToken = 'Enter the API token.'
        NeedStack = 'Select at least one stack.'
        SettingsSaved = 'Settings saved.'
        SetupCancelled = 'Setup cancelled.'
        LoadServices = 'Loading services...'
        DuplicateHint = 'id {0}'
        RunningHint = 'running'
        StoppedHint = 'stopped'
        Pulling = 'Downloading'
        Redeploying = 'Redeploying'
        statusActual = 'up to date'
        statusPinned = 'pinned'
        statusSkipped = 'skipped'
        statusUpdate = 'update available'
        statusError = 'check error'
        statusUnknown = 'unknown'
        statusPinMismatch = 'pin mismatch'
    }
}

function Get-UiText {
    param([Parameter(Mandatory = $true)][string]$Key)
    return [string]$script:Strings[$script:Language][$Key]
}

function New-IconLabel {
    param(
        [Parameter(Mandatory = $true)][string]$Icon,
        [Parameter(Mandatory = $true)][string]$Text
    )

    $panel = New-Object System.Windows.Controls.StackPanel
    $panel.Orientation = [System.Windows.Controls.Orientation]::Horizontal

    $iconBlock = New-Object System.Windows.Controls.TextBlock
    $iconBlock.Text = $Icon
    $iconBlock.FontFamily = New-Object System.Windows.Media.FontFamily 'Segoe Fluent Icons, Segoe MDL2 Assets'
    $iconBlock.FontSize = 14
    $iconBlock.Margin = New-Object System.Windows.Thickness 0, 0, 8, 0
    $iconBlock.VerticalAlignment = [System.Windows.VerticalAlignment]::Center

    $textBlock = New-Object System.Windows.Controls.TextBlock
    $textBlock.Text = $Text
    $textBlock.VerticalAlignment = [System.Windows.VerticalAlignment]::Center

    [void]$panel.Children.Add($iconBlock)
    [void]$panel.Children.Add($textBlock)
    return $panel
}

function Set-IconButtonContent {
    param(
        [Parameter(Mandatory = $true)]$Button,
        [Parameter(Mandatory = $true)][string]$Icon,
        [Parameter(Mandatory = $true)][string]$Text
    )

    $Button.Content = New-IconLabel -Icon $Icon -Text $Text
}

function Translate-Status {
    param([string]$Status)
    switch ($Status) {
        'актуален' { return Get-UiText 'statusActual' }
        'закреплён' { return Get-UiText 'statusPinned' }
        'пропущен' { return Get-UiText 'statusSkipped' }
        'есть обновление' { return Get-UiText 'statusUpdate' }
        'ошибка проверки' { return Get-UiText 'statusError' }
        'неизвестен' { return Get-UiText 'statusUnknown' }
        'pin не совпадает' { return Get-UiText 'statusPinMismatch' }
        default { return $Status }
    }
}

function Translate-UiMessage {
    param([string]$Message)
    if ([string]::IsNullOrWhiteSpace($Message) -or $script:Language -eq 'ru') {
        return $Message
    }

    $map = [ordered]@{
        'Начинаю проверку стеков' = 'Starting stack check'
        'Проверка завершена, обновление не запускалось.' = 'Check finished, no stacks were updated.'
        'Проверка завершена' = 'Check finished'
        'Начинаю обновление стеков' = 'Starting stack updates'
        'Обновление завершено.' = 'Update finished.'
        'Готово.' = 'Done.'
        'есть обновление' = 'update available'
        'ошибка проверки' = 'check error'
        'актуален' = 'up to date'
        'закреплён' = 'pinned'
        'пропущен' = 'skipped'
        'неизвестен' = 'unknown'
        'pin не совпадает' = 'pin mismatch'
        'Portainer: ложный outdated' = 'Portainer: false outdated'
        'есть в ignoreImages' = 'listed in ignoreImages'
        'исключён в настройках' = 'excluded in settings'
        'контейнер сервиса не найден' = 'service container not found'
        'локальный digest отличается от pin в compose' = 'local digest does not match the compose pin'
        'у локального образа нет RepoDigests' = 'local image has no RepoDigests'
        'локально' = 'local'
        'Registry не вернул bearer token' = 'Registry did not return a bearer token'
        'Не удалось получить токен registry' = 'Failed to get registry token'
        'Приложение ещё не настроено. Откройте Start-Stackwatch.bat и завершите первоначальную настройку.' = 'The app is not configured yet. Open Start-Stackwatch.bat and finish first-time setup.'
    }

    $translated = $Message
    foreach ($key in $map.Keys) {
        $translated = $translated.Replace($key, $map[$key])
    }
    $translated = $translated -replace 'Проверка стека (.+) \((\d+) из (\d+)\)', 'Checking stack $1 ($2 of $3)'
    $translated = $translated -replace 'Обновление стека (.+) \((\d+) из (\d+)\)', 'Updating stack $1 ($2 of $3)'
    $translated = $translated -replace 'Стек (.+) обновлён\.', 'Stack $1 updated.'
    $translated = $translated -replace 'Не удалось обновить ([^:]+):', 'Failed to update $1:'
    $translated = $translated -replace 'Registry (.+) вернул HTTP (\d+) для (.+)', 'Registry $1 returned HTTP $2 for $3'
    $translated = $translated -replace 'Registry запросил авторизацию без WWW-Authenticate: (.+)', 'Registry requested auth without WWW-Authenticate: $1'
    $translated = $translated -replace 'Не разобран WWW-Authenticate для (.+)', 'Could not parse WWW-Authenticate for $1'
    $translated = $translated -replace 'Registry не вернул Docker-Content-Digest для (.+)', 'Registry did not return Docker-Content-Digest for $1'
    $translated = $translated -replace 'Не найдены стеки: (.+)\. Доступные имена: (.+)', 'Stacks not found: $1. Available names: $2'
    $translated = $translated -replace 'Ошибки обновления: (.+)', 'Update errors: $1'
    $translated = $translated -replace '^Скачивание ', 'Downloading '
    $translated = $translated -replace '^Переразвёртывание стека ', 'Redeploying stack '
    return $translated
}

function Set-RoundedClip {
    param(
        [Parameter(Mandatory = $true)]$Element,
        [double]$Radius = 14
    )

    $apply = {
        param($sender)
        if ($sender.ActualWidth -le 0 -or $sender.ActualHeight -le 0) { return }
        $sender.Clip = New-Object System.Windows.Media.RectangleGeometry (
            (New-Object System.Windows.Rect 0, 0, $sender.ActualWidth, $sender.ActualHeight),
            $Radius,
            $Radius
        )
    }.GetNewClosure()

    $Element.Add_SizeChanged({
            param($sender, $eventArgs)
            & $apply $sender
        }.GetNewClosure())
    & $apply $Element
}

function Update-ThemeSlider {
    $index = 0
    switch ($script:ThemePreference) {
        'light' { $index = 1 }
        'dark' { $index = 2 }
        default { $index = 0 }
    }

    $animation = New-Object System.Windows.Media.Animation.ThicknessAnimation
    $animation.To = New-Object System.Windows.Thickness (3 + (40 * $index)), 0, 0, 0
    $animation.Duration = [TimeSpan]::FromMilliseconds(220)
    $themeThumb.BeginAnimation([System.Windows.FrameworkElement]::MarginProperty, $animation)

    $themeSystemButton.ToolTip = Get-UiText 'ThemeSystem'
    $themeLightButton.ToolTip = Get-UiText 'ThemeLight'
    $themeDarkButton.ToolTip = Get-UiText 'ThemeDark'
}

function Update-LangSlider {
    $index = 0
    if ($script:Language -eq 'ru') { $index = 1 }

    $animation = New-Object System.Windows.Media.Animation.ThicknessAnimation
    $animation.To = New-Object System.Windows.Thickness (3 + (40 * $index)), 0, 0, 0
    $animation.Duration = [TimeSpan]::FromMilliseconds(220)
    $langThumb.BeginAnimation([System.Windows.FrameworkElement]::MarginProperty, $animation)
}

function Update-StatusPanelVisibility {
    if ($script:StatusPanelVisible) {
        $statusColumn.Width = New-Object System.Windows.GridLength 320
        $statusBorder.Visibility = [System.Windows.Visibility]::Visible
        $statusToggleButton.ToolTip = Get-UiText 'HideStatus'
        $hideStatusButton.ToolTip = Get-UiText 'HideStatus'
    }
    else {
        $statusColumn.Width = New-Object System.Windows.GridLength 0
        $statusBorder.Visibility = [System.Windows.Visibility]::Collapsed
        $statusToggleButton.ToolTip = Get-UiText 'ShowStatus'
    }
}

function Apply-UiLanguage {
    $window.Title = Get-UiText 'WindowTitle'
    $titleText.Text = Get-UiText 'WindowTitle'
    $subtitleText.Text = Get-UiText 'Subtitle'
    Set-IconButtonContent -Button $checkButton -Icon ([string][char]0xE721) -Text (Get-UiText 'Check')
    $statusTitle.Text = Get-UiText 'StatusTitle'
    $settingsButton.ToolTip = Get-UiText 'Settings'
    Update-ActionButtons
    if ($script:ProgressLabelRaw) {
        $progressLabel.Text = Translate-UiMessage $script:ProgressLabelRaw
    }
    elseif (-not $script:IsBusy -and $script:Rows.Count -eq 0) {
        $progressLabel.Text = Get-UiText 'Ready'
    }

    $stacksGrid.Columns[0].Header = Get-UiText 'ColSelect'
    $stacksGrid.Columns[1].Header = Get-UiText 'ColStack'
    $stacksGrid.Columns[2].Header = Get-UiText 'ColStatus'
    $stacksGrid.Columns[3].Header = Get-UiText 'ColImages'
    $stacksGrid.Columns[4].Header = Get-UiText 'ColDetails'

    if ($script:LastReports.Count -gt 0) {
        $script:Rows.Clear()
        foreach ($report in $script:LastReports) {
            Update-StackRow -Report $report
        }
    }

    Refresh-StatusList
    Update-ThemeSlider
    Update-LangSlider
    Update-StatusPanelVisibility
}

function Add-StatusLine {
    param([string]$Message)

    $entry = [pscustomobject]@{
        Time    = Get-Date -Format 'HH:mm:ss'
        Message = $Message
    }
    [void]$script:StatusMessages.Add($entry)
    $item = '{0}  {1}' -f $entry.Time, (Translate-UiMessage $entry.Message)
    [void]$statusList.Items.Add($item)
    $statusList.ScrollIntoView($statusList.Items[$statusList.Items.Count - 1])
}

function Refresh-StatusList {
    $statusList.Items.Clear()
    foreach ($entry in $script:StatusMessages) {
        [void]$statusList.Items.Add(('{0}  {1}' -f $entry.Time, (Translate-UiMessage $entry.Message)))
    }
    if ($statusList.Items.Count -gt 0) {
        $statusList.ScrollIntoView($statusList.Items[$statusList.Items.Count - 1])
    }
}

function Set-BusyState {
    param([bool]$Busy)

    $script:IsBusy = $Busy
    $checkButton.IsEnabled = -not $Busy
    $updateButton.IsEnabled = -not $Busy
    $forceButton.IsEnabled = -not $Busy
    $langEnButton.IsEnabled = -not $Busy
    $langRuButton.IsEnabled = -not $Busy
    $themeSystemButton.IsEnabled = -not $Busy
    $themeLightButton.IsEnabled = -not $Busy
    $themeDarkButton.IsEnabled = -not $Busy
    $settingsButton.IsEnabled = -not $Busy
}

function Set-ProgressState {
    param(
        [int]$Current,
        [int]$Total,
        [string]$Label,
        [double]$Percent = -1
    )

    $valuePercent = 0
    if ($Percent -ge 0) {
        $valuePercent = [Math]::Min(100, $Percent)
    }
    elseif ($Total -gt 0) {
        $valuePercent = [Math]::Round(($Current / [double]$Total) * 100, 1)
    }

    $progressBar.BeginAnimation([System.Windows.Controls.ProgressBar]::ValueProperty, $null)
    $progressBar.Value = $valuePercent
    $animation = New-Object System.Windows.Media.Animation.DoubleAnimation
    $animation.To = $valuePercent
    $animation.Duration = [TimeSpan]::FromMilliseconds(300)
    $animation.EasingFunction = New-Object System.Windows.Media.Animation.QuadraticEase
    $progressBar.BeginAnimation([System.Windows.Controls.ProgressBar]::ValueProperty, $animation)
    $progressValue.Text = '{0}%' -f [int][Math]::Round($valuePercent)
    if ($Label) {
        $script:ProgressLabelRaw = $Label
        $progressLabel.Text = Translate-UiMessage $Label
    }
}

function Get-RowDetails {
    param($Report)

    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($image in @($Report.Images)) {
        $detail = [string]$image.Detail
        if ([string]::IsNullOrWhiteSpace($detail)) {
            $detail = '—'
        }
        else {
            $detail = Translate-UiMessage $detail
        }
        $lines.Add(('{0} | {1} | {2} | {3}' -f $image.Service, (Translate-Status $image.Status), $image.Image, $detail))
    }
    return @($lines)
}

function Update-StackRow {
    param($Report)

    $existing = $null
    foreach ($row in $script:Rows) {
        if ($row.Name -eq $Report.Name) {
            $existing = $row
            break
        }
    }

    $errorSummary = '—'
    if ($Report.PSObject.Properties['ErrorSummary'] -and -not [string]::IsNullOrWhiteSpace([string]$Report.ErrorSummary)) {
        $errorSummary = [string]$Report.ErrorSummary
    }

    $isSelected = $false
    if ($null -ne $existing) {
        $isSelected = [bool]$existing.IsSelected
    }
    elseif ($script:SelectedStacks -contains [string]$Report.Name) {
        $isSelected = $true
    }

    $payload = [pscustomobject]@{
        Name         = [string]$Report.Name
        IsSelected   = $isSelected
        Status       = Translate-Status ([string]$Report.OurStatus)
        Summary      = Translate-UiMessage ([string]$Report.Summary)
        ErrorSummary = Translate-UiMessage $errorSummary
        Details      = @(Get-RowDetails -Report $Report)
    }

    if ($null -eq $existing) {
        [void]$script:Rows.Add($payload)
    }
    else {
        $index = $script:Rows.IndexOf($existing)
        $script:Rows[$index] = $payload
    }
}

function Get-SelectedStackNames {
    $names = New-Object System.Collections.Generic.List[string]
    foreach ($row in $script:Rows) {
        if ($row.IsSelected) {
            [void]$names.Add([string]$row.Name)
        }
    }
    $script:SelectedStacks.Clear()
    foreach ($name in $names) {
        [void]$script:SelectedStacks.Add($name)
    }
    return @($names)
}

function Update-ActionButtons {
    $selectedCount = @(Get-SelectedStackNames).Count
    if ($selectedCount -gt 0) {
        Set-IconButtonContent -Button $updateButton -Icon ([string][char]0xE895) -Text (Get-UiText 'UpdateSelected')
        Set-IconButtonContent -Button $forceButton -Icon ([string][char]0xE945) -Text (Get-UiText 'ForceSelected')
    }
    else {
        Set-IconButtonContent -Button $updateButton -Icon ([string][char]0xE895) -Text (Get-UiText 'Update')
        Set-IconButtonContent -Button $forceButton -Icon ([string][char]0xE945) -Text (Get-UiText 'Force')
    }
}

function Apply-UiTheme {
    param([Parameter(Mandatory = $true)][string]$Preference)

    $script:ThemePreference = $Preference
    $script:EffectiveTheme = Resolve-EffectiveTheme -Preference $Preference
    $dark = $script:EffectiveTheme -eq 'dark'
    $accent = ConvertTo-Brush $script:AccentHex

    if ($dark) {
        $windowBg = '#66101820'
        $text = ConvertTo-Brush '#F3F7FA'
        $muted = ConvertTo-Brush '#B7C3CE'
        $panel = ConvertTo-Brush '#66202A33'
        $panelBorder = ConvertTo-Brush '#66FFFFFF'
        $buttonBg = ConvertTo-Brush '#66303A44'
        $row = '#332A333C'
        $altRow = '#222A333C'
        $headerBg = ConvertTo-Brush '#88303A44'
        $gridLine = ConvertTo-Brush '#33FFFFFF'
        $scrollThumb = ConvertTo-Brush '#D0C5D0D8'
    }
    else {
        $windowBg = '#33F4FBFC'
        $text = ConvertTo-Brush '#24343C'
        $muted = ConvertTo-Brush '#5C6F78'
        $panel = ConvertTo-Brush '#73FFFFFF'
        $panelBorder = ConvertTo-Brush '#99FFFFFF'
        $buttonBg = ConvertTo-Brush '#B8FFFFFF'
        $row = '#66FFFFFF'
        $altRow = '#40FFFFFF'
        $headerBg = ConvertTo-Brush '#99FFFFFF'
        $gridLine = ConvertTo-Brush '#55FFFFFF'
        $scrollThumb = ConvertTo-Brush '#C890A0A8'
    }

    $window.Background = ConvertTo-Brush $windowBg
    $window.Foreground = $text
    $thumbBrush = $window.Resources['ScrollThumbBrush']
    if ($thumbBrush -is [System.Windows.Media.SolidColorBrush]) {
        $thumbBrush.Color = $scrollThumb.Color
    }
    $window.Resources['AccentBrush'] = (ConvertTo-Brush $script:AccentHex).PSObject.BaseObject
    $stacksGrid.Foreground = $text
    $titleText.Foreground = $accent
    $subtitleText.Foreground = $muted
    $progressLabel.Foreground = $muted
    $progressValue.Foreground = $accent
    $statusTitle.Foreground = $accent
    $tableBorder.Background = $panel
    $tableBorder.BorderBrush = $panelBorder
    $statusBorder.Background = $panel
    $statusBorder.BorderBrush = $panelBorder
    $statusList.Foreground = $text
    $progressBar.Foreground = $accent
    $progressBar.Background = $panel
    $progressBar.BorderBrush = $panelBorder

    foreach ($button in @($checkButton, $updateButton, $forceButton, $settingsButton, $statusToggleButton)) {
        $button.Background = $buttonBg
        $button.Foreground = $text
        $button.BorderBrush = $accent
    }

    $themeSlider.Background = $buttonBg
    $themeSlider.BorderBrush = $accent
    $themeThumb.Background = $accent
    $themeSystemButton.Foreground = $text
    $themeLightButton.Foreground = $text
    $themeDarkButton.Foreground = $text
    switch ($script:ThemePreference) {
        'light' { $themeLightButton.Foreground = ConvertTo-Brush '#FFFFFF' }
        'dark' { $themeDarkButton.Foreground = ConvertTo-Brush '#FFFFFF' }
        default { $themeSystemButton.Foreground = ConvertTo-Brush '#FFFFFF' }
    }

    $langSlider.Background = $buttonBg
    $langSlider.BorderBrush = $accent
    $langThumb.Background = $accent
    $langEnButton.Foreground = $text
    $langRuButton.Foreground = $text
    if ($script:Language -eq 'en') {
        $langEnButton.Foreground = ConvertTo-Brush '#FFFFFF'
    }
    else {
        $langRuButton.Foreground = ConvertTo-Brush '#FFFFFF'
    }

    $hideStatusButton.Foreground = $text

    $stacksGrid.Foreground = $text
    $stacksGrid.RowBackground = ConvertTo-Brush $row
    $stacksGrid.AlternatingRowBackground = ConvertTo-Brush $altRow
    $stacksGrid.HorizontalGridLinesBrush = $gridLine
    $stacksGrid.VerticalGridLinesBrush = $gridLine

    $headerStyle = New-Object System.Windows.Style ([System.Windows.Controls.Primitives.DataGridColumnHeader])
    $headerStyle.Setters.Add((New-Object System.Windows.Setter ([System.Windows.Controls.Control]::BackgroundProperty, $headerBg)))
    $headerStyle.Setters.Add((New-Object System.Windows.Setter ([System.Windows.Controls.Control]::ForegroundProperty, $accent)))
    $headerStyle.Setters.Add((New-Object System.Windows.Setter ([System.Windows.Controls.Control]::PaddingProperty, (New-Object System.Windows.Thickness 14, 10, 14, 10))))
    $headerStyle.Setters.Add((New-Object System.Windows.Setter ([System.Windows.Controls.Control]::FontWeightProperty, [System.Windows.FontWeights]::SemiBold)))
    $headerStyle.Setters.Add((New-Object System.Windows.Setter ([System.Windows.Controls.Control]::VerticalContentAlignmentProperty, [System.Windows.VerticalAlignment]::Center)))
    $headerStyle.Setters.Add((New-Object System.Windows.Setter ([System.Windows.Controls.Control]::HorizontalContentAlignmentProperty, [System.Windows.HorizontalAlignment]::Left)))
    $headerStyle.Setters.Add((New-Object System.Windows.Setter ([System.Windows.Controls.Control]::FontFamilyProperty, (New-Object System.Windows.Media.FontFamily 'Segoe UI Variable Text, Segoe UI'))))
    $stacksGrid.ColumnHeaderStyle = $headerStyle

    $cellStyle = New-Object System.Windows.Style ([System.Windows.Controls.DataGridCell])
    $cellStyle.Setters.Add((New-Object System.Windows.Setter ([System.Windows.Controls.Control]::ForegroundProperty, $text)))
    $cellStyle.Setters.Add((New-Object System.Windows.Setter ([System.Windows.Controls.Control]::BackgroundProperty, [System.Windows.Media.Brushes]::Transparent)))
    $cellStyle.Setters.Add((New-Object System.Windows.Setter ([System.Windows.Controls.Control]::PaddingProperty, (New-Object System.Windows.Thickness 14, 0, 14, 0))))
    $cellStyle.Setters.Add((New-Object System.Windows.Setter ([System.Windows.Controls.Control]::BorderThicknessProperty, (New-Object System.Windows.Thickness 0))))
    $cellStyle.Setters.Add((New-Object System.Windows.Setter ([System.Windows.Controls.Control]::VerticalContentAlignmentProperty, [System.Windows.VerticalAlignment]::Center)))
    $stacksGrid.CellStyle = $cellStyle

    Set-NativeTitleBar -Window $window -Dark $dark
}

function Show-ConfirmDialog {
    param(
        [string]$Title,
        [string]$Message
    )

    $result = [System.Windows.MessageBox]::Show(
        $window,
        $Message,
        $Title,
        [System.Windows.MessageBoxButton]::YesNo,
        [System.Windows.MessageBoxImage]::Question
    )
    return $result -eq [System.Windows.MessageBoxResult]::Yes
}

function Get-CheckBoxFromSource {
    param($Source)

    $current = $Source
    while ($null -ne $current) {
        if ($current -is [System.Windows.Controls.CheckBox]) {
            return $current
        }
        if ($current -is [System.Windows.Media.Visual] -or $current -is [System.Windows.Media.Media3D.Visual3D]) {
            $current = [System.Windows.Media.VisualTreeHelper]::GetParent($current)
        }
        else {
            break
        }
    }
    return $null
}

function Find-VisualCheckBox {
    param($Parent)

    if ($null -eq $Parent) { return $null }
    if ($Parent -is [System.Windows.Controls.CheckBox]) { return $Parent }
    if (-not ($Parent -is [System.Windows.DependencyObject])) { return $null }

    $count = [System.Windows.Media.VisualTreeHelper]::GetChildrenCount($Parent)
    for ($i = 0; $i -lt $count; $i++) {
        $child = [System.Windows.Media.VisualTreeHelper]::GetChild($Parent, $i)
        $found = Find-VisualCheckBox -Parent $child
        if ($null -ne $found) { return $found }
    }
    return $null
}

function Sync-ListBoxCheckState {
    param(
        $ListBox,
        [Parameter(Mandatory = $true)][string]$PropertyName
    )

    if ($null -eq $ListBox) { return }
    foreach ($item in @($ListBox.Items)) {
        if ($null -eq $item -or -not $item.PSObject.Properties[$PropertyName]) { continue }
        $container = $ListBox.ItemContainerGenerator.ContainerFromItem($item)
        if ($null -eq $container) { continue }
        $box = Find-VisualCheckBox -Parent $container
        if ($null -ne $box) {
            $item.$PropertyName = [bool]$box.IsChecked
        }
    }
}

function Get-CatalogDisplayName {
    param($Item)

    $parts = @([string]$Item.Name)
    if ($Item.DuplicateName) {
        $parts += ((Get-UiText 'DuplicateHint') -f $Item.Id)
        if ($Item.IsRunning) {
            $parts += (Get-UiText 'RunningHint')
        }
        else {
            $parts += (Get-UiText 'StoppedHint')
        }
    }
    return ($parts -join ' · ')
}

function Show-StackwatchSettings {
    param([switch]$FirstRun)

    $settingsXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="900" Height="660"
        MinWidth="780" MinHeight="580"
        WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI Variable Text, Segoe UI"
        FontSize="14"
        Background="#F4FBFC">
  <Window.Resources>
    <SolidColorBrush x:Key="ScrollThumbBrush" Color="#C890A0A8"/>
    <SolidColorBrush x:Key="AccentBrush" Color="#FF0078D4"/>
    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="#F3F7FA"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="CheckBox">
            <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
              <Border x:Name="Box" Width="18" Height="18" CornerRadius="5" BorderThickness="1.5"
                      BorderBrush="#99A0A8B0" Background="#33FFFFFF" VerticalAlignment="Center">
                <Path x:Name="CheckMark" Data="M 3.4 9.1 L 7.1 12.7 L 14.4 4.6" Stroke="White"
                      StrokeThickness="2" StrokeStartLineCap="Round" StrokeEndLineCap="Round"
                      Visibility="Collapsed"/>
              </Border>
              <ContentPresenter Margin="8,0,0,0" VerticalAlignment="Center" RecognizesAccessKey="True"/>
            </StackPanel>
            <ControlTemplate.Triggers>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="Box" Property="Background" Value="{DynamicResource AccentBrush}"/>
                <Setter TargetName="Box" Property="BorderBrush" Value="{DynamicResource AccentBrush}"/>
                <Setter TargetName="CheckMark" Property="Visibility" Value="Visible"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter Property="Opacity" Value="0.45"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="ScrollBar">
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Width" Value="12"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ScrollBar">
            <Grid Background="{TemplateBinding Background}">
              <Track x:Name="PART_Track" IsDirectionReversed="True">
                <Track.DecreaseRepeatButton>
                  <RepeatButton Command="ScrollBar.PageUpCommand" Opacity="0" Focusable="False"/>
                </Track.DecreaseRepeatButton>
                <Track.IncreaseRepeatButton>
                  <RepeatButton Command="ScrollBar.PageDownCommand" Opacity="0" Focusable="False"/>
                </Track.IncreaseRepeatButton>
                <Track.Thumb>
                  <Thumb>
                    <Thumb.Template>
                      <ControlTemplate TargetType="Thumb">
                        <Border Background="{StaticResource ScrollThumbBrush}" CornerRadius="4" Margin="2,3"/>
                      </ControlTemplate>
                    </Thumb.Template>
                  </Thumb>
                </Track.Thumb>
              </Track>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="Button">
      <Setter Property="Background" Value="#B8FFFFFF"/>
      <Setter Property="Foreground" Value="#24343C"/>
      <Setter Property="BorderBrush" Value="#99FFFFFF"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="14,8"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FontSize" Value="14"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border Background="{TemplateBinding Background}"
                    BorderBrush="{TemplateBinding BorderBrush}"
                    BorderThickness="{TemplateBinding BorderThickness}"
                    CornerRadius="10"
                    Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="TextBox">
      <Setter Property="Padding" Value="10,6"/>
      <Setter Property="BorderThickness" Value="1"/>
    </Style>
    <Style TargetType="PasswordBox">
      <Setter Property="Padding" Value="10,6"/>
      <Setter Property="BorderThickness" Value="1"/>
    </Style>
    <Style TargetType="ListBox">
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="6"/>
    </Style>
    <Style TargetType="ListBoxItem">
      <Setter Property="Padding" Value="4,3"/>
      <Setter Property="Foreground" Value="#F3F7FA"/>
    </Style>
  </Window.Resources>
  <Grid Margin="18">
    <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="*"/>
      <RowDefinition Height="Auto"/>
    </Grid.RowDefinitions>
    <TextBlock x:Name="SettingsTitleText" FontSize="22" FontWeight="SemiBold" Margin="0,0,0,12"
               FontFamily="Segoe UI Variable Display, Segoe UI Variable Text, Segoe UI"/>
    <Grid Grid.Row="1" Margin="0,0,0,12">
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="*"/>
        <ColumnDefinition Width="*"/>
        <ColumnDefinition Width="Auto"/>
      </Grid.ColumnDefinitions>
      <StackPanel Grid.Column="0" Margin="0,0,10,0">
        <TextBlock x:Name="UrlLabelText" Margin="0,0,0,4"/>
        <TextBox x:Name="UrlBox" Height="36"/>
      </StackPanel>
      <StackPanel Grid.Column="1" Margin="0,0,10,0">
        <TextBlock x:Name="TokenLabelText" Margin="0,0,0,4"/>
        <PasswordBox x:Name="TokenBox" Height="36"/>
        <TextBlock x:Name="TokenHintText" FontSize="12" Margin="0,4,0,0"/>
      </StackPanel>
      <Button x:Name="TestButton" Grid.Column="2" VerticalAlignment="Bottom" Margin="0,0,0,22" Padding="12,8"/>
    </Grid>
    <Grid Grid.Row="2">
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="*"/>
        <ColumnDefinition Width="*"/>
      </Grid.ColumnDefinitions>
      <DockPanel Grid.Column="0" Margin="0,0,10,0">
        <TextBlock x:Name="WatchedTitleText" DockPanel.Dock="Top" FontWeight="SemiBold" Margin="0,0,0,8"/>
        <ListBox x:Name="WatchList"/>
      </DockPanel>
      <DockPanel Grid.Column="1">
        <TextBlock x:Name="ServicesTitleText" DockPanel.Dock="Top" FontWeight="SemiBold" Margin="0,0,0,8"/>
        <ListBox x:Name="ServiceList"/>
      </DockPanel>
    </Grid>
    <StackPanel Grid.Row="3" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,14,0,0">
      <Button x:Name="SaveButton" Padding="16,8" Margin="0,0,10,0"/>
      <Button x:Name="CancelButton" Padding="16,8"/>
    </StackPanel>
  </Grid>
</Window>
'@

    $settingsReader = New-Object System.Xml.XmlNodeReader ([xml]$settingsXaml)
    $dialog = [Windows.Markup.XamlReader]::Load($settingsReader)
    if ($null -ne $window -and $window.IsVisible) {
        $dialog.Owner = $window
    }
    if (Test-Path -LiteralPath $script:IconPath) {
        $dialog.Icon = [System.Windows.Media.Imaging.BitmapFrame]::Create([Uri]$script:IconPath)
    }

    $titleBlock = $dialog.FindName('SettingsTitleText')
    $urlLabel = $dialog.FindName('UrlLabelText')
    $tokenLabel = $dialog.FindName('TokenLabelText')
    $tokenHint = $dialog.FindName('TokenHintText')
    $urlBox = $dialog.FindName('UrlBox')
    $tokenBox = $dialog.FindName('TokenBox')
    $testButton = $dialog.FindName('TestButton')
    $watchList = $dialog.FindName('WatchList')
    $serviceList = $dialog.FindName('ServiceList')
    $watchedTitle = $dialog.FindName('WatchedTitleText')
    $servicesTitle = $dialog.FindName('ServicesTitleText')
    $saveButton = $dialog.FindName('SaveButton')
    $cancelButton = $dialog.FindName('CancelButton')

    if ($FirstRun) {
        $dialog.Title = Get-UiText 'SetupTitle'
        $titleBlock.Text = Get-UiText 'SetupTitle'
        $dialog.WindowStartupLocation = 'CenterScreen'
    }
    else {
        $dialog.Title = Get-UiText 'SettingsTitle'
        $titleBlock.Text = Get-UiText 'SettingsTitle'
    }
    $urlLabel.Text = Get-UiText 'UrlLabel'
    $tokenLabel.Text = Get-UiText 'TokenLabel'
    $tokenHint.Text = Get-UiText 'TokenKeep'
    Set-IconButtonContent -Button $testButton -Icon ([string][char]0xE968) -Text (Get-UiText 'TestConnection')
    $watchedTitle.Text = Get-UiText 'WatchedStacks'
    $servicesTitle.Text = Get-UiText 'StackServices'
    Set-IconButtonContent -Button $saveButton -Icon ([string][char]0xE74E) -Text (Get-UiText 'Save')
    Set-IconButtonContent -Button $cancelButton -Icon ([string][char]0xE711) -Text (Get-UiText 'Cancel')

    $settings = Get-StackwatchSettings
    $urlBox.Text = [string]$settings.portainerUrl
    if ($FirstRun) {
        $tokenHint.Visibility = [System.Windows.Visibility]::Collapsed
    }

    $script:SettingsRows = New-Object System.Collections.ObjectModel.ObservableCollection[object]
    $settingsRows = $script:SettingsRows
    $watchList.ItemsSource = $settingsRows

    $watchTemplate = @'
<DataTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">
  <CheckBox IsChecked="{Binding IsWatched, Mode=OneWay}" Content="{Binding DisplayName}" Margin="4" VerticalAlignment="Center"/>
</DataTemplate>
'@
    $serviceTemplate = @'
<DataTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">
  <CheckBox IsChecked="{Binding IsTracked, Mode=OneWay}" Content="{Binding Name}" Margin="4" VerticalAlignment="Center"/>
</DataTemplate>
'@
    $watchList.ItemTemplate = [Windows.Markup.XamlReader]::Parse($watchTemplate)
    $serviceList.ItemTemplate = [Windows.Markup.XamlReader]::Parse($serviceTemplate)

    $watchClick = [System.Windows.RoutedEventHandler]{
        param($sender, $eventArgs)
        $box = Get-CheckBoxFromSource -Source $eventArgs.OriginalSource
        if ($null -ne $box -and $null -ne $box.DataContext -and $box.DataContext.PSObject.Properties['IsWatched']) {
            $box.DataContext.IsWatched = [bool]$box.IsChecked
        }
    }
    $serviceClick = [System.Windows.RoutedEventHandler]{
        param($sender, $eventArgs)
        $box = Get-CheckBoxFromSource -Source $eventArgs.OriginalSource
        if ($null -ne $box -and $null -ne $box.DataContext -and $box.DataContext.PSObject.Properties['IsTracked']) {
            $box.DataContext.IsTracked = [bool]$box.IsChecked
        }
    }
    $watchList.AddHandler([System.Windows.Controls.CheckBox]::ClickEvent, $watchClick)
    $watchList.AddHandler([System.Windows.Controls.CheckBox]::CheckedEvent, $watchClick)
    $watchList.AddHandler([System.Windows.Controls.CheckBox]::UncheckedEvent, $watchClick)
    $serviceList.AddHandler([System.Windows.Controls.CheckBox]::ClickEvent, $serviceClick)
    $serviceList.AddHandler([System.Windows.Controls.CheckBox]::CheckedEvent, $serviceClick)
    $serviceList.AddHandler([System.Windows.Controls.CheckBox]::UncheckedEvent, $serviceClick)

    $serviceCache = @{}
    $excludeCache = @{}
    $selectedState = @{ Row = $null }
    foreach ($entry in @(Get-WatchedStackEntries)) {
        $excludeCache[$entry.Name.ToLowerInvariant()] = @($entry.ExcludeServices)
    }

    $saveCurrentServiceExcludes = {
        $row = $selectedState.Row
        if ($null -eq $row -or $null -eq $serviceList.ItemsSource) { return }
        $exclude = @()
        foreach ($service in @($serviceList.ItemsSource)) {
            if (-not $service.IsTracked) {
                $exclude += [string]$service.Name
            }
        }
        $row.ExcludeServices = $exclude
        $excludeCache[$row.Name.ToLowerInvariant()] = $exclude
    }.GetNewClosure()

    $loadCatalog = {
        $url = $urlBox.Text.Trim()
        $token = $tokenBox.Password
        if ([string]::IsNullOrWhiteSpace($url)) {
            throw (Get-UiText 'NeedUrl')
        }
        if ([string]::IsNullOrWhiteSpace($token)) {
            if ($FirstRun -or -not (Test-StackwatchConfigured)) {
                throw (Get-UiText 'NeedToken')
            }
            $token = Get-ApiToken
        }

        Connect-PortainerSession -PortainerUrl $url -Token $token
        $catalog = @(Get-PortainerStackCatalog)
        $watched = @(Get-WatchedStackEntries)
        $watchedKeys = @{}
        foreach ($entry in $watched) {
            $watchedKeys[$entry.Name.ToLowerInvariant()] = $entry
        }

        $settingsRows.Clear()
        foreach ($item in $catalog) {
            $key = $item.Name.ToLowerInvariant()
            $isWatched = $watchedKeys.ContainsKey($key)
            if ($isWatched -and $watchedKeys[$key].Id -gt 0) {
                $isWatched = ([int]$watchedKeys[$key].Id -eq [int]$item.Id)
            }
            elseif ($isWatched -and $item.DuplicateName -and -not $item.IsRunning) {
                $isWatched = $false
            }

            $exclude = @()
            if ($excludeCache.ContainsKey($key)) {
                $exclude = @($excludeCache[$key])
            }

            [void]$settingsRows.Add([pscustomobject]@{
                    Id          = [int]$item.Id
                    Name        = [string]$item.Name
                    DisplayName = Get-CatalogDisplayName -Item $item
                    IsWatched   = [bool]$isWatched
                    DuplicateName = [bool]$item.DuplicateName
                    IsRunning   = [bool]$item.IsRunning
                    ExcludeServices = $exclude
                    ServicesLoaded = $false
                })
        }
    }.GetNewClosure()

    $loadServices = {
        param($row)
        & $saveCurrentServiceExcludes
        $serviceList.ItemsSource = $null
        $selectedState.Row = $row
        if ($null -eq $row) { return }
        $cacheKey = [string]$row.Id
        if (-not $serviceCache.ContainsKey($cacheKey)) {
            $names = @(Get-StackServiceNames -StackId ([int]$row.Id))
            $serviceCache[$cacheKey] = $names
        }

        $exclude = @($row.ExcludeServices)
        $items = New-Object System.Collections.ObjectModel.ObservableCollection[object]
        foreach ($name in @($serviceCache[$cacheKey])) {
            $tracked = -not (Test-ExcludedService -Service $name -ExcludeServices $exclude)
            [void]$items.Add([pscustomobject]@{
                    Name      = [string]$name
                    IsTracked = [bool]$tracked
                    StackId   = [int]$row.Id
                })
        }
        $serviceList.ItemsSource = $items
        $row.ServicesLoaded = $true
    }.GetNewClosure()

    $tokenFilePath = $script:TokenPath
    $dialog.Add_Loaded({
            try {
                $hasSavedToken = $false
                if (Test-Path -LiteralPath $tokenFilePath) {
                    try {
                        $savedToken = Get-ApiToken
                        $hasSavedToken = -not [string]::IsNullOrWhiteSpace($savedToken)
                    }
                    catch {
                        $hasSavedToken = $false
                    }
                }
                if (-not [string]::IsNullOrWhiteSpace($urlBox.Text) -and ($hasSavedToken -or -not [string]::IsNullOrWhiteSpace($tokenBox.Password))) {
                    & $loadCatalog
                }
            }
            catch {
                [System.Windows.MessageBox]::Show($dialog, $_.Exception.Message, $dialog.Title) | Out-Null
            }
        }.GetNewClosure())

    $testButton.Add_Click({
            try {
                & $loadCatalog
                [System.Windows.MessageBox]::Show($dialog, (Get-UiText 'ConnectionOk'), $dialog.Title) | Out-Null
            }
            catch {
                [System.Windows.MessageBox]::Show($dialog, $_.Exception.Message, $dialog.Title) | Out-Null
            }
        }.GetNewClosure())

    $watchList.Add_SelectionChanged({
            try {
                $row = $watchList.SelectedItem
                & $loadServices $row
            }
            catch {
                [System.Windows.MessageBox]::Show($dialog, $_.Exception.Message, $dialog.Title) | Out-Null
            }
        }.GetNewClosure())

    $saveButton.Add_Click({
            try {
                $url = $urlBox.Text.Trim()
                if ([string]::IsNullOrWhiteSpace($url)) { throw (Get-UiText 'NeedUrl') }

                $token = $tokenBox.Password
                if ([string]::IsNullOrWhiteSpace($token)) {
                    if ($FirstRun -or -not (Test-Path -LiteralPath $tokenFilePath)) {
                        throw (Get-UiText 'NeedToken')
                    }
                    $existing = ''
                    try { $existing = Get-ApiToken } catch { $existing = '' }
                    if ([string]::IsNullOrWhiteSpace($existing)) {
                        throw (Get-UiText 'NeedToken')
                    }
                }
                else {
                    Save-ApiToken -Token $token
                }

                if ($settingsRows.Count -eq 0) {
                    & $loadCatalog
                }

                Sync-ListBoxCheckState -ListBox $watchList -PropertyName 'IsWatched'
                Sync-ListBoxCheckState -ListBox $serviceList -PropertyName 'IsTracked'
                & $saveCurrentServiceExcludes

                $entries = @()
                foreach ($row in $settingsRows) {
                    if (-not $row.IsWatched) { continue }
                    $exclude = @()
                    if ($row.ExcludeServices) { $exclude = @($row.ExcludeServices) }
                    elseif ($excludeCache.ContainsKey($row.Name.ToLowerInvariant())) {
                        $exclude = @($excludeCache[$row.Name.ToLowerInvariant()])
                    }
                    $entries += [pscustomobject]@{
                        Name            = [string]$row.Name
                        Id              = [int]$row.Id
                        ExcludeServices = $exclude
                    }
                }

                if ($entries.Count -eq 0) {
                    throw (Get-UiText 'NeedStack')
                }

                Save-StackwatchSettings -PortainerUrl $url
                Save-WatchedStackEntries -Entries $entries
                $dialog.DialogResult = $true
                $dialog.Close()
            }
            catch {
                [System.Windows.MessageBox]::Show($dialog, $_.Exception.Message, $dialog.Title) | Out-Null
            }
        }.GetNewClosure())

    $cancelButton.Add_Click({
            $dialog.DialogResult = $false
            $dialog.Close()
        }.GetNewClosure())

    $dark = $script:EffectiveTheme -eq 'dark'
    $accent = ConvertTo-Brush $script:AccentHex
    if ($dark) {
        $dialogBg = ConvertTo-Brush '#FF1B242C'
        $dialogFg = ConvertTo-Brush '#F3F7FA'
        $fieldBg = ConvertTo-Brush '#FF24303A'
        $fieldBorder = ConvertTo-Brush '#66FFFFFF'
        $buttonBg = ConvertTo-Brush '#66303A44'
        $scrollThumb = ConvertTo-Brush '#D0C5D0D8'
    }
    else {
        $dialogBg = ConvertTo-Brush '#FFF4FBFC'
        $dialogFg = ConvertTo-Brush '#24343C'
        $fieldBg = ConvertTo-Brush '#FFFFFFFF'
        $fieldBorder = ConvertTo-Brush '#99C5D0D6'
        $buttonBg = ConvertTo-Brush '#E6FFFFFF'
        $scrollThumb = ConvertTo-Brush '#C890A0A8'
    }

    $dialog.Background = $dialogBg
    $dialog.Foreground = $dialogFg
    $titleBlock.Foreground = $accent
    $tokenHint.Foreground = $dialogFg
    $dialog.Resources['AccentBrush'] = (ConvertTo-Brush $script:AccentHex).PSObject.BaseObject
    foreach ($field in @($urlBox, $tokenBox, $watchList, $serviceList)) {
        $field.Background = $fieldBg
        $field.Foreground = $dialogFg
        $field.BorderBrush = $fieldBorder
    }
    $itemStyle = New-Object System.Windows.Style ([System.Windows.Controls.ListBoxItem])
    $itemStyle.Setters.Add((New-Object System.Windows.Setter ([System.Windows.Controls.Control]::ForegroundProperty, $dialogFg)))
    $itemStyle.Setters.Add((New-Object System.Windows.Setter ([System.Windows.Controls.Control]::PaddingProperty, (New-Object System.Windows.Thickness 4, 3, 4, 3))))
    $watchList.ItemContainerStyle = $itemStyle
    $serviceList.ItemContainerStyle = $itemStyle
    $watchList.Foreground = $dialogFg
    $serviceList.Foreground = $dialogFg
    foreach ($button in @($testButton, $saveButton, $cancelButton)) {
        $button.Background = $buttonBg
        $button.Foreground = $dialogFg
        $button.BorderBrush = $accent
    }
    $dialogThumb = $dialog.Resources['ScrollThumbBrush']
    if ($dialogThumb -is [System.Windows.Media.SolidColorBrush]) {
        $dialogThumb.Color = $scrollThumb.Color
    }

    $dialog.Add_SourceInitialized({
            Set-NativeTitleBar -Window $dialog -Dark $dark
        }.GetNewClosure())

    return [bool]$dialog.ShowDialog()
}

function Get-CachedUpdateReports {
    param(
        [Parameter(Mandatory = $true)][ValidateSet('update', 'force')][string]$Action,
        [string[]]$SelectedNames
    )

    $reports = @($script:LastReports)
    if ($reports.Count -eq 0) {
        return @()
    }

    $toUpdate = @($reports)
    if ($Action -eq 'update') {
        $toUpdate = @($reports | Where-Object { $_.NeedsUpdate })
    }
    if (@($SelectedNames).Count -gt 0) {
        $toUpdate = @($toUpdate | Where-Object { $SelectedNames -contains $_.Name })
    }
    return @($toUpdate)
}

function Confirm-AndStartUpdate {
    param(
        [Parameter(Mandatory = $true)][object[]]$Reports,
        [object[]]$ToUpdate = @()
    )

    $script:LastReports = @($Reports)
    foreach ($report in $script:LastReports) {
        Update-StackRow -Report $report
    }

    if (@($ToUpdate).Count -eq 0) {
        $emptyKey = 'NothingToUpdate'
        if (@(Get-SelectedStackNames).Count -gt 0 -or $script:SelectedStacks.Count -gt 0) {
            $emptyKey = 'NothingSelectedToUpdate'
        }
        Add-StatusLine (Get-UiText $emptyKey)
        Set-ProgressState -Current 1 -Total 1 -Label (Get-UiText $emptyKey)
        Set-BusyState -Busy $false
        return
    }

    $names = ($ToUpdate | ForEach-Object { $_.Name }) -join [Environment]::NewLine
    $hasSelection = $script:SelectedStacks.Count -gt 0
    $title = Get-UiText 'ConfirmTitle'
    $message = (Get-UiText 'ConfirmBody') -f $names
    if ($script:PendingAction -eq 'force') {
        $title = Get-UiText 'ConfirmForceTitle'
        if ($hasSelection) {
            $title = Get-UiText 'ConfirmForceSelectedTitle'
        }
    }
    elseif ($hasSelection) {
        $title = Get-UiText 'ConfirmSelectedTitle'
    }

    if (Show-ConfirmDialog -Title $title -Message $message) {
        Set-BusyState -Busy $true
        Add-StatusLine (Get-UiText 'Confirmed')
        Start-UpdateWorker -Reports $ToUpdate
    }
    else {
        Add-StatusLine (Get-UiText 'Cancelled')
        Set-ProgressState -Current 1 -Total 1 -Label (Get-UiText 'Cancelled')
        Set-BusyState -Busy $false
    }
}

function Start-Worker {
    param(
        [Parameter(Mandatory = $true)][ValidateSet('check', 'update', 'force')][string]$Action
    )

    if ($script:IsBusy) { return }

    $selectedNames = @(Get-SelectedStackNames)
    $script:PendingAction = $Action

    if ($Action -ne 'check' -and $selectedNames.Count -gt 0 -and @($script:LastReports).Count -gt 0) {
        $cached = @(Get-CachedUpdateReports -Action $Action -SelectedNames $selectedNames)
        Confirm-AndStartUpdate -Reports @($script:LastReports) -ToUpdate $cached
        return
    }

    $script:Rows.Clear()
    $script:StatusMessages.Clear()
    $statusList.Items.Clear()
    Set-ProgressState -Current 0 -Total 1 -Label (Get-UiText 'Starting')
    Set-BusyState -Busy $true
    Add-StatusLine (Get-UiText 'Starting')

    $script:Queue = [System.Collections.Concurrent.ConcurrentQueue[object]]::new()
    $runspace = [runspacefactory]::CreateRunspace()
    $runspace.ApartmentState = 'MTA'
    $runspace.Open()

    $worker = [powershell]::Create()
    $worker.Runspace = $runspace
    [void]$worker.AddScript({
            param($EnginePath, $Action, $Queue, $SelectedNames)

            $ErrorActionPreference = 'Stop'
            . $EnginePath -AsLibrary
            $script:ConsoleOutput = $false

            $onProgress = {
                param($EventData)
                $Queue.Enqueue($EventData)
            }

            try {
                Initialize-StackUpdater -OnProgress $onProgress
                $reports = @(Invoke-StackCheck)

                if ($Action -eq 'check') {
                    $Queue.Enqueue([pscustomobject]@{
                            Type    = 'worker-done'
                            Message = 'Проверка завершена, обновление не запускалось.'
                            Current = 1
                            Total   = 1
                            Report  = $reports
                        })
                    return
                }

                $toUpdate = @($reports)
                if ($Action -eq 'update') {
                    $toUpdate = @($reports | Where-Object { $_.NeedsUpdate })
                }
                if (@($SelectedNames).Count -gt 0) {
                    $toUpdate = @($toUpdate | Where-Object { $SelectedNames -contains $_.Name })
                }

                $Queue.Enqueue([pscustomobject]@{
                        Type    = 'confirm-update'
                        Message = $Action
                        Current = 0
                        Total   = $toUpdate.Count
                        Report  = @{
                            Reports  = $reports
                            ToUpdate = $toUpdate
                        }
                    })
            }
            catch {
                $Queue.Enqueue([pscustomobject]@{
                        Type    = 'error'
                        Message = $_.Exception.Message
                        Current = 0
                        Total   = 0
                        Report  = $null
                    })
            }
            finally {
                Close-StackUpdater
            }
        }).AddArgument($script:EnginePath).AddArgument($Action).AddArgument($script:Queue).AddArgument($selectedNames)

    $script:Worker = $worker
    $script:WorkerHandle = $worker.BeginInvoke()
}

function Start-UpdateWorker {
    param([object[]]$Reports)

    $script:Queue = [System.Collections.Concurrent.ConcurrentQueue[object]]::new()
    $runspace = [runspacefactory]::CreateRunspace()
    $runspace.ApartmentState = 'MTA'
    $runspace.Open()

    $worker = [powershell]::Create()
    $worker.Runspace = $runspace
    [void]$worker.AddScript({
            param($EnginePath, $Reports, $Queue)

            $ErrorActionPreference = 'Stop'
            . $EnginePath -AsLibrary
            $script:ConsoleOutput = $false

            $onProgress = {
                param($EventData)
                $Queue.Enqueue($EventData)
            }

            try {
                Initialize-StackUpdater -OnProgress $onProgress
                Invoke-StackUpdates -Reports $Reports
                $Queue.Enqueue([pscustomobject]@{
                        Type    = 'worker-done'
                        Message = 'Обновление завершено.'
                        Current = 1
                        Total   = 1
                        Report  = $null
                    })
            }
            catch {
                $Queue.Enqueue([pscustomobject]@{
                        Type    = 'error'
                        Message = $_.Exception.Message
                        Current = 0
                        Total   = 0
                        Report  = $null
                    })
            }
            finally {
                Close-StackUpdater
            }
        }).AddArgument($script:EnginePath).AddArgument($Reports).AddArgument($script:Queue)

    $script:Worker = $worker
    $script:WorkerHandle = $worker.BeginInvoke()
}

function Complete-Worker {
    if ($null -ne $script:Worker) {
        try { $script:Worker.EndInvoke($script:WorkerHandle) } catch { }
        $script:Worker.Dispose()
        $script:Worker = $null
        $script:WorkerHandle = $null
    }
}

function Receive-WorkerEvents {
    if ($null -eq $script:Queue) { return }

    $eventData = $null
    while ($script:Queue.TryDequeue([ref]$eventData)) {
        switch ($eventData.Type) {
            'check-start' {
                Set-ProgressState -Current 0 -Total $eventData.Total -Label $eventData.Message
                Add-StatusLine $eventData.Message
            }
            'check-stack' {
                Set-ProgressState -Current ($eventData.Current - 1) -Total $eventData.Total -Label $eventData.Message
                Add-StatusLine $eventData.Message
            }
            'check-result' {
                if ($eventData.Report) {
                    Update-StackRow -Report $eventData.Report
                    Update-ActionButtons
                }
                Set-ProgressState -Current $eventData.Current -Total $eventData.Total -Label $eventData.Message
                Add-StatusLine $eventData.Message
            }
            'check-done' {
                Set-ProgressState -Current $eventData.Total -Total $eventData.Total -Label $eventData.Message
                Add-StatusLine $eventData.Message
            }
            'confirm-update' {
                $payload = $eventData.Report
                Complete-Worker
                Confirm-AndStartUpdate -Reports @($payload.Reports) -ToUpdate @($payload.ToUpdate)
                return
            }
            'update-start' {
                Set-ProgressState -Current 0 -Total $eventData.Total -Label $eventData.Message
                Add-StatusLine $eventData.Message
            }
            'update-stack' {
                Set-ProgressState -Current ($eventData.Current - 1) -Total $eventData.Total -Label $eventData.Message
                Add-StatusLine $eventData.Message
            }
            'pull-progress' {
                $pullPercent = -1
                if ($eventData.PSObject.Properties['Percent']) {
                    $pullPercent = [double]$eventData.Percent
                }
                Set-ProgressState -Current $eventData.Current -Total $eventData.Total -Label $eventData.Message -Percent $pullPercent
            }
            'redeploy-progress' {
                $redeployPercent = -1
                if ($eventData.PSObject.Properties['Percent']) {
                    $redeployPercent = [double]$eventData.Percent
                }
                Set-ProgressState -Current $eventData.Current -Total $eventData.Total -Label $eventData.Message -Percent $redeployPercent
                Add-StatusLine $eventData.Message
            }
            'update-done' {
                Set-ProgressState -Current $eventData.Current -Total $eventData.Total -Label $eventData.Message
                Add-StatusLine $eventData.Message
            }
            'worker-done' {
                if ($eventData.Report) {
                    $script:LastReports = @($eventData.Report)
                }
                Add-StatusLine $eventData.Message
                Set-ProgressState -Current 1 -Total 1 -Label $eventData.Message
                Set-BusyState -Busy $false
                Update-ActionButtons
                Complete-Worker
            }
            'error' {
                Add-StatusLine $eventData.Message
                Set-ProgressState -Current 0 -Total 1 -Label 'Ошибка'
                Set-BusyState -Busy $false
                Complete-Worker
            }
            default {
                if ($eventData.Message) {
                    Add-StatusLine $eventData.Message
                }
            }
        }
    }
}

$timer = New-Object System.Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMilliseconds(200)
$timer.Add_Tick({ Receive-WorkerEvents })
$timer.Start()

$checkButton.Add_Click({ Start-Worker -Action 'check' })
$updateButton.Add_Click({ Start-Worker -Action 'update' })
$forceButton.Add_Click({ Start-Worker -Action 'force' })
$selectionHandler = [System.Windows.RoutedEventHandler]{
    param($sender, $eventArgs)
    if ($eventArgs.OriginalSource -is [System.Windows.Controls.CheckBox]) {
        Update-ActionButtons
    }
}
$stacksGrid.AddHandler([System.Windows.Controls.CheckBox]::CheckedEvent, $selectionHandler)
$stacksGrid.AddHandler([System.Windows.Controls.CheckBox]::UncheckedEvent, $selectionHandler)
$stacksGrid.AddHandler([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent, $selectionHandler)

function Test-IsInsideCheckBox {
    param($Source)

    $current = $Source
    while ($null -ne $current) {
        if ($current -is [System.Windows.Controls.CheckBox]) {
            return $true
        }
        $current = [System.Windows.Media.VisualTreeHelper]::GetParent($current)
    }
    return $false
}

function Get-ParentDataGridRow {
    param($Source)

    $current = $Source
    while ($null -ne $current) {
        if ($current -is [System.Windows.Controls.DataGridRow]) {
            return $current
        }
        $current = [System.Windows.Media.VisualTreeHelper]::GetParent($current)
    }
    return $null
}

$stacksGrid.Add_MouseDoubleClick({
        param($sender, $eventArgs)
        if (Test-IsInsideCheckBox -Source $eventArgs.OriginalSource) {
            return
        }

        $row = Get-ParentDataGridRow -Source $eventArgs.OriginalSource
        if ($null -eq $row) {
            return
        }

        if ($row.DetailsVisibility -eq [System.Windows.Visibility]::Visible) {
            $row.DetailsVisibility = [System.Windows.Visibility]::Collapsed
        }
        else {
            $row.DetailsVisibility = [System.Windows.Visibility]::Visible
        }
        $eventArgs.Handled = $true
    })

function Set-ThemePreference {
    param([Parameter(Mandatory = $true)][string]$Preference)

    $script:ThemePreference = $Preference
    Save-UiPreferences
    Apply-UiTheme -Preference $Preference
    Update-ThemeSlider
}

function Set-LanguagePreference {
    param([Parameter(Mandatory = $true)][string]$Language)

    $script:Language = $Language
    Save-UiPreferences
    Apply-UiLanguage
    Apply-UiTheme -Preference $script:ThemePreference
    Add-StatusLine (Get-UiText 'LangChanged')
}

function Set-StatusPanelVisible {
    param([bool]$Visible)

    $script:StatusPanelVisible = $Visible
    Save-UiPreferences
    Update-StatusPanelVisibility
}

$themeSystemButton.Add_Click({ Set-ThemePreference -Preference 'system' })
$themeLightButton.Add_Click({ Set-ThemePreference -Preference 'light' })
$themeDarkButton.Add_Click({ Set-ThemePreference -Preference 'dark' })
$langEnButton.Add_Click({ Set-LanguagePreference -Language 'en' })
$langRuButton.Add_Click({ Set-LanguagePreference -Language 'ru' })
$hideStatusButton.Add_Click({ Set-StatusPanelVisible -Visible $false })
$statusToggleButton.Add_Click({ Set-StatusPanelVisible -Visible (-not $script:StatusPanelVisible) })
$settingsButton.Add_Click({
        if ($script:IsBusy) { return }
        try {
            if (Show-StackwatchSettings) {
                $script:Rows.Clear()
                $script:LastReports = @()
                Add-StatusLine (Get-UiText 'SettingsSaved')
                Start-Worker -Action 'check'
            }
        }
        catch {
            [System.Windows.MessageBox]::Show($window, $_.Exception.Message, (Get-UiText 'SettingsTitle')) | Out-Null
        }
    })

$window.Add_SourceInitialized({
        Apply-UiTheme -Preference $script:ThemePreference
        Apply-UiLanguage
    })
$window.Add_Loaded({
        Set-RoundedClip -Element $tableBorder -Radius 14
        Set-RoundedClip -Element $statusBorder -Radius 14
        Apply-UiTheme -Preference $script:ThemePreference
        Apply-UiLanguage
        $script:UiReady = $true
    })

$window.Add_Closing({
        param($sender, $eventArgs)
        if ($script:IsBusy) {
            $answer = [System.Windows.MessageBox]::Show(
                $window,
                (Get-UiText 'CloseBusy'),
                (Get-UiText 'CloseTitle'),
                [System.Windows.MessageBoxButton]::YesNo,
                [System.Windows.MessageBoxImage]::Warning
            )
            if ($answer -ne [System.Windows.MessageBoxResult]::Yes) {
                $eventArgs.Cancel = $true
                return
            }
        }
        $timer.Stop()
        if ($null -ne $script:Worker) {
            try { $script:Worker.Stop() } catch { }
            Complete-Worker
        }
    })

if (-not (Test-StackwatchConfigured)) {
    Apply-UiTheme -Preference $script:ThemePreference
    try {
        $setupOk = Show-StackwatchSettings -FirstRun
    }
    catch {
        [System.Windows.MessageBox]::Show($_.Exception.Message, (Get-UiText 'SetupTitle')) | Out-Null
        exit 1
    }
    if (-not $setupOk) {
        [System.Windows.MessageBox]::Show((Get-UiText 'SetupCancelled'), (Get-UiText 'SetupTitle')) | Out-Null
        exit 0
    }
}

Add-StatusLine (Get-UiText 'StartHint')
[void]$window.ShowDialog()
