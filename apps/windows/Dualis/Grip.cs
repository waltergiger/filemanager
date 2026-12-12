using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;

namespace Dualis;

/// A divider that can be dragged sideways. It reports how far the pointer has moved since the drag began; what
/// that changes is up to the window. A double click asks for the default.
public sealed class Grip : Grid
{
    private bool dragging;
    private double origin;

    public event Action? DragStarted;
    public event Action<double>? Dragged;
    public event Action? DragEnded;
    public event Action? ResetRequested;

    public Grip()
    {
        ProtectedCursor = InputSystemCursor.Create(InputSystemCursorShape.SizeWestEast);
        IsDoubleTapEnabled = true;
        PointerPressed += (_, e) =>
        {
            dragging = CapturePointer(e.Pointer);
            // Measured against the window, not against the grip: the grip itself moves while it is dragged.
            origin = e.GetCurrentPoint(null).Position.X;
            if (dragging) DragStarted?.Invoke();
            e.Handled = true;
        };
        PointerMoved += (_, e) =>
        {
            if (dragging) Dragged?.Invoke(e.GetCurrentPoint(null).Position.X - origin);
        };
        PointerReleased += (_, e) => Finish(e);
        PointerCaptureLost += (_, _) => { if (dragging) { dragging = false; DragEnded?.Invoke(); } };
        DoubleTapped += (_, _) => ResetRequested?.Invoke();
    }

    private void Finish(PointerRoutedEventArgs e)
    {
        if (!dragging) return;
        dragging = false;
        ReleasePointerCapture(e.Pointer);
        DragEnded?.Invoke();
    }
}
