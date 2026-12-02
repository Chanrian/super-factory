# Super Factory v1.0.2

[Simplified Chinese guide](README.zh-CN.md)

Super Factory turns a solved Factory Planner production line into one building. A factory reserves the required machines, beacons and modules, then consumes materials and power to produce in batches. Use the management center to organize plans and versions and manage the factories that use them.

Requires Factorio 2.1.24 or later in the 2.1 series and [Factory Planner](https://mods.factorio.com/mod/factoryplanner) 2.1.21 or later.

## Factory module slots

Small, medium and large factories have 2, 3 and 4 dedicated slots. While in reach, select a module and its quality on the All or Equipment tab in factory details. Click an empty slot to install one from your inventory or an occupied slot to take it back. Leave beacon fields empty in the FP lines to use these slots. Machine modules already included in the FP plan are still required equipment.

Speed changes batch throughput. Efficiency reduces power use to a minimum of 20% of the scaled FP base power. Productivity adds only to the FP target output, retains its energy cost and has no speed penalty. Surplus byproducts keep their normal quantities. Changes apply at the next batch start. Packed factories retain their installed modules. New blueprint and clone placements start with empty slots.

## Quick start

1. **Solve and import a plan.** In Factory Planner, select a solved plan in a district with a specific planet or space-platform location. Use the Super Factory button in the FP toolbar, or open **Super Factory** with `Ctrl + Shift + F` and select **Import from Factory Planner**. If Super Factory asks you to refresh a plan, select that plan in FP and use **Refresh production** before retrying. **Calculate emissions** is optional. Turning it off imports the plan with zero pollution.
2. **Place and bind a factory.** The toolbar picks the smallest factory that fits on left-click, at least a medium factory on middle-click, or a large factory on right-click. Place the factory to bind the imported plan. For an existing factory, open its details, choose the plan and bind it. New factories start paused.
3. **Install equipment and connect supplies.** Open the input inventory and add the listed machines, beacons and modules. Supply the ingredients and connect the factory to power. When a plan makes fluid products, open **Fluid ports** in factory details and assign their outlets.
4. **Resume production and collect the outputs.** Use **Resume production** in factory details or hover over the factory and press `Shift + P`. At 1×, a new batch runs for 60 seconds at full power. Use the factory’s output inventory or connect the appropriate pickup side.

## Where to connect

[View the small factory layout diagram](docs/factory-layout.png).

| New layout | Small 8×8 | Medium 12×12 | Large 16×16 |
|---|---:|---:|---:|
| Item pickup along the east edge | 8 tiles | 12 tiles | 16 tiles |
| Fluid ports on the north and south edges | 4 in, 4 out | 6 in, 6 out | 8 in, 8 out |

Feed items from the west with inserters or loaders. The east edge shares one output inventory. Pipe inputs are on the north and assigned fluid outputs are on the south.

Older factories with the south pickup layout still deliver items along a short strip toward the east end of the **south** edge. The small, medium and large versions have 2, 3 and 3 pickup tiles respectively. Check the Alt-mode markers for the saved layout after rebuilding a packed factory or placing an old blueprint with saved settings.

## Changing plans and recovering a batch

Each new batch rounds solid ingredient requirements up after applying the output multiplier. Storage, supply requests, and consumption use the same whole-item counts.

Pausing keeps paid work. Choose **Stop after cycle** and clear any blocked deliveries before changing plans. If a removed recipe or prototype makes the batch impossible to complete, open **Review blocked batch or unavailable outputs** in the factory details. Check the factory, plan version and work before confirming. The factory keeps its inventory, retained inputs, stored power and production records.

If an older plan needs its recipe productivity verified, refresh that plan in Factory Planner and use **Save as new version** from its original plan entry. When the refreshed solution matches the original materials, products, equipment, power and pollution, the same version can resume.

## Credits and license

Super Factory is based on [Magic Huts](https://mods.factorio.com/mod/magic-huts) by Quezler and distributed under the [MIT License](LICENSE).
