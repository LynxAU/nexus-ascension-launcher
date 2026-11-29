using System;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Interactivity;
using NexusAscension.Launcher.Core;
using NexusAscension.Launcher.ViewModels;

namespace NexusAscension.Launcher.Views;

public partial class SignUpDialog : Window
{
    public SignUpDialog()
    {
        InitializeComponent();
    }

    protected override void OnOpened(EventArgs e)
    {
        base.OnOpened(e);
        NameBox.Focus();
    }

    protected override void OnClosed(EventArgs e)
    {
        // closing the dialog abandons a Google sign-up that is waiting for the browser
        (DataContext as SignUpViewModel)?.CancelGoogle();
        base.OnClosed(e);
    }

    protected override void OnKeyDown(KeyEventArgs e)
    {
        if (e.Key == Key.Escape)
        {
            Close();
            e.Handled = true;
            return;
        }
        base.OnKeyDown(e);
    }

    void OnDragPressed(object? sender, PointerPressedEventArgs e)
    {
        if (e.GetCurrentPoint(this).Properties.IsLeftButtonPressed)
            BeginMoveDrag(e);
    }

    void OnCloseClick(object? sender, RoutedEventArgs e) => Close();

    void OnConfirmKeyDown(object? sender, KeyEventArgs e)
    {
        if (e.Key == Key.Enter && DataContext is SignUpViewModel vm)
            _ = vm.CreateCommand.ExecuteAsync(null);
    }

    void OnPrivacyClick(object? sender, RoutedEventArgs e) => SystemBrowser.Open(SignUpViewModel.PrivacyUri);
}
