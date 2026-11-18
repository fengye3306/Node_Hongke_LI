目前没有一个开源项目能直接完整替代海康 VisionMaster：既包含 Qt 工业节点编辑器，又包含视觉算子、图执行、调试、相机、PLC、权限、工程管理。

```cpp
QtNodes             节点编辑器
    +
Taskflow / oneTBB   图执行与并发调度
    +
OpenCV / 自研算法   工业视觉算子
    +
BehaviorTree.CPP    可选的设备控制编排
```


